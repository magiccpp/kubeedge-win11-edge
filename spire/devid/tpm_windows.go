//go:build windows

package main

import (
	"io"

	"github.com/google/go-tpm/legacy/tpm2"
)

// openTPM uses the Windows TPM Base Services; needs an elevated process.
func openTPM() (io.ReadWriteCloser, error) { return tpm2.OpenTPM() }
