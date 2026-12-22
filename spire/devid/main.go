// devid provisions a TPM-bound DevID (IEEE 802.1AR style) for SPIRE's tpm_devid node attestor.
//
// SPIRE has no provisioning tool of its own, and the existing one (HPE devid-provisioning-tool) is
// written for Linux. This one runs on Windows (TBS) and Linux, and its key layout matches what the
// SPIRE agent expects: an RSA signing key under the "high range" RSA storage root key (H-1 template).
//
// On the node (administrator):
//
//	devid probe                          what the TPM allows, EK certificate, EK hash
//	devid request  -dir D                creates DevID key + attestation key, writes D/request.json
//	devid activate -dir D                solves D/challenge.json, writes D/response.json
//	devid ek-chain -out F                manufacturer CA certificates stored in the TPM, as PEM
//
// On the CA host:
//
//	devid ca-init   -ca C                creates the DevID CA (C/devid-ca.crt, C/devid-ca.key)
//	devid challenge -dir D -inventory F -endorsement-ca F    checks the request, writes D/challenge.json
//	devid issue     -dir D -ca C         checks D/response.json, writes D/devid.crt.pem
//
// What the CA checks before it signs: the EK certificate chains to the manufacturer CA, the EK public
// key hash is in the inventory (that line also gives the node name), the EK made from the standard
// template is the one in the certificate, the attestation key (AK) is a restricted TPM key that
// certified the DevID key, and the TPM that owns the EK can decrypt a secret bound to the AK
// (credential activation). Together: the DevID key lives in the TPM named in the inventory.
package main

import (
	"bytes"
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/asn1"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"math/big"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/google/go-tpm-tools/client"
	"github.com/google/go-tpm/legacy/tpm2"
	"github.com/google/go-tpm/legacy/tpm2/credactivation"
	"github.com/google/go-tpm/tpmutil"
)

const ekCertIndexRSA = tpmutil.Handle(0x01c00002)

type request struct {
	EKCert        []byte `json:"ek_cert"`
	EKPub         []byte `json:"ek_pub"`
	AKPub         []byte `json:"ak_pub"`
	DevIDPub      []byte `json:"devid_pub"`
	CertifyData   []byte `json:"certify_data"`
	CertifySig    []byte `json:"certify_sig"`
	Hostname      string `json:"hostname"`
	EKPublicSHA256 string `json:"ek_public_sha256"`
}

type challenge struct {
	Credential []byte `json:"credential"`
	Secret     []byte `json:"secret"`
}

type response struct {
	Secret []byte `json:"secret"`
}

type caState struct {
	ExpectedSecret []byte `json:"expected_secret"`
	RequestSHA256  string `json:"request_sha256"`
	NodeName       string `json:"node_name"`
}

func main() {
	if len(os.Args) < 2 {
		fail("usage: devid probe|request|activate|ek-chain|ca-init|challenge|issue [flags]")
	}
	fs := flag.NewFlagSet(os.Args[1], flag.ExitOnError)
	dir := fs.String("dir", ".", "working directory for request/challenge/response and key blobs")
	caDir := fs.String("ca", "ca", "DevID CA directory")
	inventory := fs.String("inventory", "inventory.txt", "lines of '<EK public key SHA-256> <node name>'")
	ekCA := fs.String("endorsement-ca", "endorsement-ca.pem", "manufacturer CA certificate(s) for the EK certificate")
	ownerPw := fs.String("owner-password", "", "TPM owner hierarchy password")
	ekPw := fs.String("endorsement-password", "", "TPM endorsement hierarchy password")
	out := fs.String("out", "endorsement-ca.pem", "output file of ek-chain")
	days := fs.Int("days", 730, "validity of the DevID certificate")
	_ = fs.Parse(os.Args[2:])

	var err error
	switch os.Args[1] {
	case "probe":
		err = probe(*ownerPw, *ekPw)
	case "request":
		err = nodeRequest(*dir, *ownerPw, *ekPw)
	case "activate":
		err = nodeActivate(*dir, *ownerPw, *ekPw)
	case "ek-chain":
		err = ekChain(*out, *ownerPw, *ekPw)
	case "ca-init":
		err = caInit(*caDir)
	case "challenge":
		err = caChallenge(*dir, *inventory, *ekCA)
	case "issue":
		err = caIssue(*dir, *caDir, *days)
	default:
		err = fmt.Errorf("unknown command %q", os.Args[1])
	}
	if err != nil {
		fail(err.Error())
	}
}

func fail(msg string) { fmt.Fprintln(os.Stderr, "devid: "+msg); os.Exit(1) }

// ---------------------------------------------------------------- TPM side

// srkTemplate is the TCG "H-1" RSA storage root key template, the one SPIRE uses for an RSA DevID.
func srkTemplate() tpm2.Public {
	t := client.SRKTemplateRSA()
	t.RSAParameters.ModulusRaw = []byte{}
	return t
}

func devIDTemplate() tpm2.Public {
	return tpm2.Public{
		Type:    tpm2.AlgRSA,
		NameAlg: tpm2.AlgSHA256,
		Attributes: tpm2.FlagFixedTPM | tpm2.FlagFixedParent | tpm2.FlagSensitiveDataOrigin |
			tpm2.FlagUserWithAuth | tpm2.FlagSign,
		RSAParameters: &tpm2.RSAParams{
			Sign:    &tpm2.SigScheme{Alg: tpm2.AlgRSASSA, Hash: tpm2.AlgSHA256},
			KeyBits: 2048,
		},
	}
}

type tpmCtx struct {
	rw      interface {
		Read([]byte) (int, error)
		Write([]byte) (int, error)
		Close() error
	}
	ownerPw string
	ekPw    string
}

func open(ownerPw, ekPw string) (*tpmCtx, error) {
	rw, err := openTPM()
	if err != nil {
		return nil, fmt.Errorf("open TPM: %w", err)
	}
	return &tpmCtx{rw: rw, ownerPw: ownerPw, ekPw: ekPw}, nil
}

func (t *tpmCtx) flush(h tpmutil.Handle) { _ = tpm2.FlushContext(t.rw, h) }

func (t *tpmCtx) srk() (tpmutil.Handle, error) {
	h, _, _, _, _, _, err := tpm2.CreatePrimaryEx(t.rw, tpm2.HandleOwner, tpm2.PCRSelection{}, t.ownerPw, "", srkTemplate())
	if err != nil {
		return 0, fmt.Errorf("create storage root key (owner hierarchy): %w", err)
	}
	return h, nil
}

func (t *tpmCtx) ek() (tpmutil.Handle, []byte, error) {
	h, _, _, _, _, _, err := tpm2.CreatePrimaryEx(t.rw, tpm2.HandleEndorsement, tpm2.PCRSelection{}, t.ekPw, "", client.DefaultEKTemplateRSA())
	if err != nil {
		return 0, nil, fmt.Errorf("create endorsement key (endorsement hierarchy): %w", err)
	}
	pub, _, _, err := tpm2.ReadPublic(t.rw, h)
	if err != nil {
		t.flush(h)
		return 0, nil, fmt.Errorf("read EK public: %w", err)
	}
	enc, err := pub.Encode()
	if err != nil {
		t.flush(h)
		return 0, nil, err
	}
	return h, enc, nil
}

func (t *tpmCtx) ekCert() ([]byte, error) {
	raw, err := tpm2.NVRead(t.rw, ekCertIndexRSA)
	if err != nil {
		return nil, fmt.Errorf("read EK certificate at NV index %08x: %w", ekCertIndexRSA, err)
	}
	var v asn1.RawValue
	if _, err := asn1.Unmarshal(raw, &v); err != nil {
		return nil, fmt.Errorf("EK certificate is not DER: %w", err)
	}
	return v.FullBytes, nil
}

// ekChain writes the CA certificates the manufacturer put next to the EK certificate (TCG EK Credential
// Profile: concatenated DER from NV index 0x01c00100 on). On Windows naiwo/ek-chain.ps1 does the same
// from the registry. The certificates are public; whether they are trusted is decided on the server.
func ekChain(out, ownerPw, ekPw string) error {
	t, err := open(ownerPw, ekPw)
	if err != nil {
		return err
	}
	defer t.rw.Close()
	var der, pemOut []byte
	for i := tpmutil.Handle(0x01c00100); i <= 0x01c001ff; i++ {
		b, err := tpm2.NVRead(t.rw, i)
		if err != nil {
			break
		}
		der = append(der, b...)
	}
	for len(der) > 0 {
		var v asn1.RawValue
		rest, err := asn1.Unmarshal(der, &v)
		if err != nil {
			break // padding after the last certificate
		}
		der = rest
		c, err := x509.ParseCertificate(v.FullBytes)
		if err != nil {
			continue
		}
		fmt.Printf("%s  <-  %s  until %s\n", c.Subject, c.Issuer, c.NotAfter.Format("2006-01-02"))
		pemOut = append(pemOut, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: c.Raw})...)
	}
	if len(pemOut) == 0 {
		return errors.New("no CA certificates in the TPM (NV index 0x01c00100)")
	}
	return os.WriteFile(out, pemOut, 0o644)
}

func ekHash(ekPubEncoded []byte) (string, error) {
	pub, err := tpm2.DecodePublic(ekPubEncoded)
	if err != nil {
		return "", err
	}
	key, err := pub.Key()
	if err != nil {
		return "", err
	}
	return keyHash(key)
}

// keyHash is the SHA-256 of the DER SubjectPublicKeyInfo: the same value for a TPM public area and
// for the key in a certificate.
func keyHash(key crypto.PublicKey) (string, error) {
	der, err := x509.MarshalPKIXPublicKey(key)
	if err != nil {
		return "", err
	}
	s := sha256.Sum256(der)
	return hex.EncodeToString(s[:]), nil
}

func probe(ownerPw, ekPw string) error {
	t, err := open(ownerPw, ekPw)
	if err != nil {
		return err
	}
	defer t.rw.Close()
	fmt.Println("TPM opened")

	srk, err := t.srk()
	fmt.Println("storage root key under owner hierarchy:", result(err))
	if err == nil {
		defer t.flush(srk)
	}
	ek, ekPub, err := t.ek()
	fmt.Println("endorsement key from the standard RSA template:", result(err))
	if err == nil {
		defer t.flush(ek)
		h, _ := ekHash(ekPub)
		fmt.Println("  EK public key SHA-256 (inventory value):", h)
	}
	certDER, err := t.ekCert()
	fmt.Println("RSA EK certificate in NV:", result(err))
	if err == nil {
		c, perr := x509.ParseCertificate(certDER)
		if perr != nil {
			fmt.Println("  parse:", perr)
		} else {
			fmt.Println("  issuer :", c.Issuer.String())
			fmt.Println("  valid  :", c.NotBefore.Format("2006-01-02"), "to", c.NotAfter.Format("2006-01-02"))
			fmt.Println("  CA URLs:", strings.Join(c.IssuingCertificateURL, " "))
			if ekPub != nil {
				ch, _ := keyHash(c.PublicKey)
				eh, _ := ekHash(ekPub)
				fmt.Println("  key in certificate = EK from template:", ch == eh)
			}
		}
	}
	if ek != 0 {
		s, err := t.ekPolicySession()
		fmt.Println("policy session authorised by the endorsement hierarchy:", result(err))
		if err == nil {
			t.flush(s)
		}
	}
	return nil
}

func result(err error) string {
	if err != nil {
		return "FAILED: " + err.Error()
	}
	return "ok"
}

func (t *tpmCtx) ekPolicySession() (tpmutil.Handle, error) {
	s, _, err := tpm2.StartAuthSession(t.rw, tpm2.HandleNull, tpm2.HandleNull, make([]byte, 16), nil,
		tpm2.SessionPolicy, tpm2.AlgNull, tpm2.AlgSHA256)
	if err != nil {
		return 0, err
	}
	_, _, err = tpm2.PolicySecret(t.rw, tpm2.HandleEndorsement,
		tpm2.AuthCommand{Session: tpm2.HandlePasswordSession, Auth: []byte(t.ekPw)}, s, nil, nil, nil, 0)
	if err != nil {
		t.flush(s)
		return 0, err
	}
	return s, nil
}

func nodeRequest(dir, ownerPw, ekPw string) error {
	if _, err := os.Stat(filepath.Join(dir, "devid.priv.blob")); err == nil {
		return errors.New("a DevID key already exists in " + dir + "; remove the files to create a new one")
	}
	t, err := open(ownerPw, ekPw)
	if err != nil {
		return err
	}
	defer t.rw.Close()
	// the EK first and flushed at once: Linux' resource manager (/dev/tpmrm0) holds three loaded
	// objects per connection, and the storage key, DevID key and attestation key fill those
	ek, ekPub, err := t.ek()
	if err != nil {
		return err
	}
	t.flush(ek)
	srk, err := t.srk()
	if err != nil {
		return err
	}
	defer t.flush(srk)

	devPriv, devPub, _, _, _, err := tpm2.CreateKey(t.rw, srk, tpm2.PCRSelection{}, "", "", devIDTemplate())
	if err != nil {
		return fmt.Errorf("create DevID key: %w", err)
	}
	akPriv, akPub, _, _, _, err := tpm2.CreateKey(t.rw, srk, tpm2.PCRSelection{}, "", "", client.AKTemplateRSA())
	if err != nil {
		return fmt.Errorf("create attestation key: %w", err)
	}
	devH, _, err := tpm2.Load(t.rw, srk, "", devPub, devPriv)
	if err != nil {
		return fmt.Errorf("load DevID key: %w", err)
	}
	defer t.flush(devH)
	akH, _, err := tpm2.Load(t.rw, srk, "", akPub, akPriv)
	if err != nil {
		return fmt.Errorf("load attestation key: %w", err)
	}
	defer t.flush(akH)

	var data, sig []byte
	for i := 0; i < 10; i++ {
		data, sig, err = tpm2.Certify(t.rw, "", "", devH, akH, nil)
		var w tpm2.Warning
		if err == nil || !(errors.As(err, &w) && w.Code == tpm2.RCRetry) {
			break
		}
		time.Sleep(500 * time.Millisecond)
	}
	if err != nil {
		return fmt.Errorf("certify DevID key with the attestation key: %w", err)
	}
	cert, err := t.ekCert()
	if err != nil {
		return err
	}
	h, err := ekHash(ekPub)
	if err != nil {
		return err
	}
	host, _ := os.Hostname()
	req := request{EKCert: cert, EKPub: ekPub, AKPub: akPub, DevIDPub: devPub, CertifyData: data, CertifySig: sig,
		Hostname: host, EKPublicSHA256: h}
	for name, b := range map[string][]byte{"devid.priv.blob": devPriv, "devid.pub.blob": devPub,
		"ak.priv.blob": akPriv, "ak.pub.blob": akPub} {
		if err := os.WriteFile(filepath.Join(dir, name), b, 0o600); err != nil {
			return err
		}
	}
	if err := writeJSON(filepath.Join(dir, "request.json"), req); err != nil {
		return err
	}
	fmt.Println("DevID key created in the TPM; EK public key SHA-256:", h)
	fmt.Println("send request.json to the CA host")
	return nil
}

func nodeActivate(dir, ownerPw, ekPw string) error {
	var ch challenge
	if err := readJSON(filepath.Join(dir, "challenge.json"), &ch); err != nil {
		return err
	}
	akPriv, err := os.ReadFile(filepath.Join(dir, "ak.priv.blob"))
	if err != nil {
		return err
	}
	akPub, err := os.ReadFile(filepath.Join(dir, "ak.pub.blob"))
	if err != nil {
		return err
	}
	t, err := open(ownerPw, ekPw)
	if err != nil {
		return err
	}
	defer t.rw.Close()
	srk, err := t.srk()
	if err != nil {
		return err
	}
	defer t.flush(srk)
	akH, _, err := tpm2.Load(t.rw, srk, "", akPub, akPriv)
	if err != nil {
		return fmt.Errorf("load attestation key: %w", err)
	}
	defer t.flush(akH)
	ek, _, err := t.ek()
	if err != nil {
		return err
	}
	defer t.flush(ek)
	s, err := t.ekPolicySession()
	if err != nil {
		return fmt.Errorf("policy session for the EK: %w", err)
	}
	secret, err := tpm2.ActivateCredentialUsingAuth(t.rw, []tpm2.AuthCommand{
		{Session: tpm2.HandlePasswordSession, Auth: nil},
		{Session: s},
	}, akH, ek, ch.Credential, ch.Secret)
	if err != nil {
		t.flush(s)
		return fmt.Errorf("activate credential: %w", err)
	}
	if err := writeJSON(filepath.Join(dir, "response.json"), response{Secret: secret}); err != nil {
		return err
	}
	// the attestation key was only needed for provisioning
	_ = os.Remove(filepath.Join(dir, "ak.priv.blob"))
	_ = os.Remove(filepath.Join(dir, "ak.pub.blob"))
	fmt.Println("challenge solved; send response.json to the CA host")
	return nil
}

// ---------------------------------------------------------------- CA side

func caInit(caDir string) error {
	if _, err := os.Stat(filepath.Join(caDir, "devid-ca.key")); err == nil {
		return errors.New("CA already exists in " + caDir)
	}
	if err := os.MkdirAll(caDir, 0o700); err != nil {
		return err
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	serial, _ := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 120))
	tmpl := &x509.Certificate{
		SerialNumber: serial, Subject: pkix.Name{CommonName: "kubeedge-lab DevID CA"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().AddDate(10, 0, 0),
		IsCA: true, BasicConstraintsValid: true, MaxPathLen: 0, MaxPathLenZero: true,
		KeyUsage: x509.KeyUsageCertSign | x509.KeyUsageCRLSign,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		return err
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(caDir, "devid-ca.key"), pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER}), 0o600); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(caDir, "devid-ca.crt"), pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o644); err != nil {
		return err
	}
	fmt.Println("DevID CA created in", caDir)
	return nil
}

func lookupInventory(path, hash string) (string, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	for _, line := range strings.Split(string(b), "\n") {
		f := strings.Fields(line)
		if len(f) >= 2 && !strings.HasPrefix(f[0], "#") && strings.EqualFold(f[0], hash) {
			return f[1], nil
		}
	}
	return "", fmt.Errorf("EK public key hash %s is not in the inventory %s", hash, path)
}

func loadPool(path string) (*x509.CertPool, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(b) {
		return nil, errors.New("no certificates in " + path)
	}
	return pool, nil
}

// verifyRequest returns the decoded AK and EK public areas after all checks that need no TPM.
func verifyRequest(req *request, inventory, ekCAPath string) (ak, ek tpm2.Public, node string, err error) {
	ekCert, err := x509.ParseCertificate(req.EKCert)
	if err != nil {
		return ak, ek, "", fmt.Errorf("EK certificate: %w", err)
	}
	roots, err := loadPool(ekCAPath)
	if err != nil {
		return ak, ek, "", err
	}
	// the SAN of an EK certificate is critical and not understood by crypto/x509
	var rest []asn1.ObjectIdentifier
	for _, oid := range ekCert.UnhandledCriticalExtensions {
		if !oid.Equal(asn1.ObjectIdentifier{2, 5, 29, 17}) {
			rest = append(rest, oid)
		}
	}
	ekCert.UnhandledCriticalExtensions = rest
	if _, err := ekCert.Verify(x509.VerifyOptions{Roots: roots, KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny}}); err != nil {
		return ak, ek, "", fmt.Errorf("EK certificate does not chain to the manufacturer CA: %w", err)
	}
	if ek, err = tpm2.DecodePublic(req.EKPub); err != nil {
		return ak, ek, "", fmt.Errorf("EK public: %w", err)
	}
	ekKey, err := ek.Key()
	if err != nil {
		return ak, ek, "", err
	}
	h1, _ := keyHash(ekKey)
	h2, _ := keyHash(ekCert.PublicKey)
	if h1 != h2 {
		return ak, ek, "", errors.New("EK public key differs from the key in the EK certificate")
	}
	// the EK must be the one the standard template produces: same attributes and policy
	tmpl := client.DefaultEKTemplateRSA()
	if ek.Attributes != tmpl.Attributes || !bytes.Equal(ek.AuthPolicy, tmpl.AuthPolicy) {
		return ak, ek, "", errors.New("EK public area does not match the standard EK template")
	}
	if node, err = lookupInventory(inventory, h1); err != nil {
		return ak, ek, "", err
	}
	if ak, err = tpm2.DecodePublic(req.AKPub); err != nil {
		return ak, ek, "", fmt.Errorf("AK public: %w", err)
	}
	need := tpm2.FlagFixedTPM | tpm2.FlagFixedParent | tpm2.FlagSensitiveDataOrigin | tpm2.FlagRestricted | tpm2.FlagSign
	if ak.Attributes&need != need {
		return ak, ek, "", errors.New("attestation key is not a restricted, TPM-generated, non-migratable signing key")
	}
	dev, err := tpm2.DecodePublic(req.DevIDPub)
	if err != nil {
		return ak, ek, "", fmt.Errorf("DevID public: %w", err)
	}
	needDev := tpm2.FlagFixedTPM | tpm2.FlagFixedParent | tpm2.FlagSensitiveDataOrigin | tpm2.FlagSign
	if dev.Attributes&needDev != needDev || dev.Attributes&tpm2.FlagRestricted != 0 {
		return ak, ek, "", errors.New("DevID key is not a TPM-generated, non-migratable signing key")
	}
	// AK signature over the certify structure, and the structure names the DevID key
	akKey, err := ak.Key()
	if err != nil {
		return ak, ek, "", err
	}
	akRSA, ok := akKey.(*rsa.PublicKey)
	if !ok {
		return ak, ek, "", errors.New("attestation key is not RSA")
	}
	sig, err := tpm2.DecodeSignature(bytes.NewBuffer(req.CertifySig))
	if err != nil || sig.RSA == nil {
		return ak, ek, "", errors.New("cannot decode the certify signature")
	}
	digest := sha256.Sum256(req.CertifyData)
	if err := rsa.VerifyPKCS1v15(akRSA, crypto.SHA256, digest[:], sig.RSA.Signature); err != nil {
		return ak, ek, "", fmt.Errorf("certify signature: %w", err)
	}
	att, err := tpm2.DecodeAttestationData(req.CertifyData)
	if err != nil {
		return ak, ek, "", err
	}
	if att.Magic != 0xff544347 || att.AttestedCertifyInfo == nil {
		return ak, ek, "", errors.New("certify data was not produced by a TPM")
	}
	if ok, err := att.AttestedCertifyInfo.Name.MatchesPublic(dev); err != nil || !ok {
		return ak, ek, "", errors.New("certify data does not name the DevID key")
	}
	return ak, ek, node, nil
}

func requestHash(req *request) string {
	b, _ := json.Marshal(req)
	s := sha256.Sum256(b)
	return hex.EncodeToString(s[:])
}

func caChallenge(dir, inventory, ekCAPath string) error {
	var req request
	if err := readJSON(filepath.Join(dir, "request.json"), &req); err != nil {
		return err
	}
	ak, ek, node, err := verifyRequest(&req, inventory, ekCAPath)
	if err != nil {
		return err
	}
	akName, err := ak.Name()
	if err != nil {
		return err
	}
	ekKey, _ := ek.Key()
	secret := make([]byte, 32)
	if _, err := rand.Read(secret); err != nil {
		return err
	}
	cred, enc, err := credactivation.Generate(akName.Digest, ekKey, int(ek.RSAParameters.Symmetric.KeyBits)/8, secret)
	if err != nil {
		return fmt.Errorf("make credential: %w", err)
	}
	if err := writeJSON(filepath.Join(dir, "challenge.json"), challenge{Credential: cred[2:], Secret: enc[2:]}); err != nil {
		return err
	}
	if err := writeJSON(filepath.Join(dir, "ca-state.json"), caState{ExpectedSecret: secret, RequestSHA256: requestHash(&req), NodeName: node}); err != nil {
		return err
	}
	fmt.Printf("request accepted for node %q (EK in inventory, EK certificate valid, DevID certified by AK)\n", node)
	fmt.Println("send challenge.json to the node; keep ca-state.json here")
	return nil
}

func caIssue(dir, caDir string, days int) error {
	var req request
	var st caState
	var resp response
	if err := readJSON(filepath.Join(dir, "request.json"), &req); err != nil {
		return err
	}
	if err := readJSON(filepath.Join(dir, "ca-state.json"), &st); err != nil {
		return err
	}
	if err := readJSON(filepath.Join(dir, "response.json"), &resp); err != nil {
		return err
	}
	if st.RequestSHA256 != requestHash(&req) {
		return errors.New("request.json changed after the challenge was made")
	}
	if subtle.ConstantTimeCompare(st.ExpectedSecret, resp.Secret) != 1 {
		return errors.New("wrong challenge response: the attestation key is not in the TPM that owns the EK")
	}
	caCertPEM, err := os.ReadFile(filepath.Join(caDir, "devid-ca.crt"))
	if err != nil {
		return err
	}
	caKeyPEM, err := os.ReadFile(filepath.Join(caDir, "devid-ca.key"))
	if err != nil {
		return err
	}
	cb, _ := pem.Decode(caCertPEM)
	kb, _ := pem.Decode(caKeyPEM)
	if cb == nil || kb == nil {
		return errors.New("cannot read the DevID CA")
	}
	caCert, err := x509.ParseCertificate(cb.Bytes)
	if err != nil {
		return err
	}
	caKey, err := x509.ParsePKCS8PrivateKey(kb.Bytes)
	if err != nil {
		return err
	}
	dev, err := tpm2.DecodePublic(req.DevIDPub)
	if err != nil {
		return err
	}
	devKey, err := dev.Key()
	if err != nil {
		return err
	}
	serial, _ := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 120))
	tmpl := &x509.Certificate{
		SerialNumber: serial,
		Subject:      pkix.Name{CommonName: st.NodeName, SerialNumber: req.EKPublicSHA256[:16], Organization: []string{"kubeedge-lab DevID"}},
		NotBefore:    time.Now().Add(-time.Hour), NotAfter: time.Now().AddDate(0, 0, days),
		KeyUsage: x509.KeyUsageDigitalSignature, BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, caCert, devKey, caKey)
	if err != nil {
		return err
	}
	out := filepath.Join(dir, "devid.crt.pem")
	if err := os.WriteFile(out, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o644); err != nil {
		return err
	}
	_ = os.Remove(filepath.Join(dir, "ca-state.json"))
	fp := sha256.Sum256(der)
	fmt.Printf("DevID certificate for %q written to %s (valid %d days, SHA-256 %x)\n", st.NodeName, out, days, fp[:8])
	return nil
}

func writeJSON(path string, v any) error {
	b, err := json.MarshalIndent(v, "", " ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, b, 0o600)
}

func readJSON(path string, v any) error {
	b, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(b, v)
}
