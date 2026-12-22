// tlscheck tells whether a TLS server that demands a client certificate (CloudHub) accepts one,
// without sending any application data, so no node session is opened or replaced.
//
//	tlscheck -addr 192.168.4.51:10000 -ca rootCA.crt -cert server.crt -key server.key
//	tlscheck -addr ... -ca rootCA.crt -selfsigned system:node:x     (negative control)
//
// With TLS 1.3 the server reports a rejected client certificate only after the handshake, on the
// first read. Accepted = the server stays silent and waits for a request (read times out).
package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"errors"
	"flag"
	"fmt"
	"math/big"
	"net"
	"os"
	"time"
)

func main() {
	addr := flag.String("addr", "", "host:port")
	caFile := flag.String("ca", "", "CA certificate of the server")
	certFile := flag.String("cert", "", "client certificate (chain) in PEM")
	keyFile := flag.String("key", "", "client key in PEM")
	self := flag.String("selfsigned", "", "use a throw-away self-signed certificate with this CN instead")
	flag.Parse()

	caPEM, err := os.ReadFile(*caFile)
	if err != nil {
		fail(err)
	}
	pool := x509.NewCertPool()
	pool.AppendCertsFromPEM(caPEM)
	var cert tls.Certificate
	if *self != "" {
		key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		tmpl := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: *self, Organization: []string{"system:nodes"}},
			NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
			KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageClientAuth}}
		der, _ := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
		cert = tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
	} else if cert, err = tls.LoadX509KeyPair(*certFile, *keyFile); err != nil {
		fail(err)
	}
	leaf, _ := x509.ParseCertificate(cert.Certificate[0])
	fmt.Printf("client certificate: %s, issuer %s, %d certificate(s) in chain, valid until %s\n",
		leaf.Subject, leaf.Issuer, len(cert.Certificate), leaf.NotAfter.Format(time.RFC3339))

	host, _, _ := net.SplitHostPort(*addr)
	conn, err := tls.DialWithDialer(&net.Dialer{Timeout: 10 * time.Second}, "tcp", *addr,
		&tls.Config{RootCAs: pool, Certificates: []tls.Certificate{cert}, ServerName: host,
			// CloudHub's certificate carries IP SANs chosen at install time; verify the chain only
			InsecureSkipVerify: true,
			VerifyPeerCertificate: func(raw [][]byte, _ [][]*x509.Certificate) error {
				c, err := x509.ParseCertificate(raw[0])
				if err != nil {
					return err
				}
				inter := x509.NewCertPool()
				for _, r := range raw[1:] { // the gateway's certificate comes with the SPIRE intermediate
					if ic, err := x509.ParseCertificate(r); err == nil {
						inter.AddCert(ic)
					}
				}
				_, err = c.Verify(x509.VerifyOptions{Roots: pool, Intermediates: inter, KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny}})
				return err
			}})
	if err != nil {
		fmt.Println("REJECTED during handshake:", err)
		os.Exit(2)
	}
	defer conn.Close()
	fmt.Println("server certificate chains to the CA; TLS", tls.VersionName(conn.ConnectionState().Version))
	_ = conn.SetReadDeadline(time.Now().Add(4 * time.Second))
	_, err = conn.Read(make([]byte, 1))
	var ne net.Error
	if errors.As(err, &ne) && ne.Timeout() {
		fmt.Println("ACCEPTED: the server took the client certificate and waits for a request")
		return
	}
	fmt.Println("REJECTED:", err)
	os.Exit(2)
}

func fail(err error) { fmt.Fprintln(os.Stderr, "tlscheck:", err); os.Exit(1) }
