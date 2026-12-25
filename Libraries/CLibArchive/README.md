This Clang module links the libarchive library provided by macOS. Xcode's macOS SDK provides the linker stub but omits the public headers.

The headers and COPYING file come from [libarchive v3.8.11](https://github.com/libarchive/libarchive/tree/v3.8.11). Crossbelt uses the archive format and filter APIs supported by the macOS library.
