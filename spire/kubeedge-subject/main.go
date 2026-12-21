// kubeedge-subject is a SPIRE server CredentialComposer plugin.
//
// EdgeCore only accepts a node certificate whose subject is CN=system:node:<node name>, and CloudHub's
// optional node authorization uses the same name (O=system:nodes). SPIRE's default X509-SVID subject
// is O=SPIRE, so this plugin rewrites it for workload SVIDs whose SPIFFE ID path starts with a prefix:
//
//	spiffe://<trust domain>/kubeedge/node/naiwo-edge  ->  O=system:nodes, CN=system:node:naiwo-edge
//
// All other SVIDs are left as they are.
package main

import (
	"context"
	"net/url"
	"strings"
	"sync"

	"github.com/spiffe/spire-plugin-sdk/pluginmain"
	"github.com/spiffe/spire-plugin-sdk/pluginsdk/support/pluginconfig"
	credentialcomposerv1 "github.com/spiffe/spire-plugin-sdk/proto/spire/plugin/server/credentialcomposer/v1"
	configv1 "github.com/spiffe/spire-plugin-sdk/proto/spire/service/common/config/v1"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type Config struct {
	PathPrefix string `hcl:"path_prefix"`
}

type Plugin struct {
	credentialcomposerv1.UnimplementedCredentialComposerServer
	configv1.UnimplementedConfigServer

	mtx    sync.RWMutex
	prefix string
}

func (p *Plugin) ComposeWorkloadX509SVID(_ context.Context, req *credentialcomposerv1.ComposeWorkloadX509SVIDRequest) (*credentialcomposerv1.ComposeWorkloadX509SVIDResponse, error) {
	p.mtx.RLock()
	prefix := p.prefix
	p.mtx.RUnlock()

	attrs := req.Attributes
	u, err := url.Parse(req.SpiffeId)
	if err != nil {
		return nil, status.Errorf(codes.InvalidArgument, "bad SPIFFE ID: %v", err)
	}
	node, ok := strings.CutPrefix(u.Path, prefix)
	if !ok || node == "" || strings.Contains(node, "/") {
		return &credentialcomposerv1.ComposeWorkloadX509SVIDResponse{Attributes: attrs}, nil
	}
	if attrs == nil {
		attrs = &credentialcomposerv1.X509SVIDAttributes{}
	}
	attrs.Subject = &credentialcomposerv1.DistinguishedName{
		Organization: []string{"system:nodes"},
		CommonName:   "system:node:" + node,
	}
	return &credentialcomposerv1.ComposeWorkloadX509SVIDResponse{Attributes: attrs}, nil
}

func (p *Plugin) Configure(_ context.Context, req *configv1.ConfigureRequest) (*configv1.ConfigureResponse, error) {
	config := new(Config)
	if err := pluginconfig.Decode(req, config); err != nil {
		return nil, status.Errorf(codes.InvalidArgument, "failed to decode configuration: %v", err)
	}
	if config.PathPrefix == "" {
		config.PathPrefix = "/kubeedge/node/"
	}
	p.mtx.Lock()
	p.prefix = config.PathPrefix
	p.mtx.Unlock()
	return &configv1.ConfigureResponse{}, nil
}

func main() {
	plugin := new(Plugin)
	pluginmain.Serve(
		credentialcomposerv1.CredentialComposerPluginServer(plugin),
		configv1.ConfigServiceServer(plugin),
	)
}
