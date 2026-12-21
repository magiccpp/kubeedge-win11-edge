//go:build !windows

package main

import (
	"io"
	"os"

	"github.com/google/go-tpm/legacy/tpm2"
)

func openTPM() (io.ReadWriteCloser, error) {
	path := os.Getenv("TPM_DEVICE")
	if path == "" {
		path = "/dev/tpmrm0"
	}
	return tpm2.OpenTPM(path)
}
