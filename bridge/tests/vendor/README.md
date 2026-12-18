# Test-only QR decoder

The independent decoder in `quirc/` is used only by `pairing_cli_probe.py` to
decode a rasterization of the terminal output. No decoder code is imported by
the bridge or host command, and the probe makes no network requests.

The source files are unmodified from `dlbeer/quirc` commit
`f2e4271ae43a15d9263704e07bc86cba5697d74d`.

- Official repository: https://github.com/dlbeer/quirc
- Pinned source: https://github.com/dlbeer/quirc/tree/f2e4271ae43a15d9263704e07bc86cba5697d74d/lib
- License: ISC, copied from upstream `LICENSE`.
- The probe compiles the vendored C source into a temporary test executable;
  it does not install or retain a decoder binary.
