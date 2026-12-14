# ClockSpeed-OSS

Experimental iOS clock scaling for timing tests in apps you own or are explicitly authorized to modify and test. The code explores scaled elapsed time and switching rates without abrupt changes to the simulated clock. It is a prototype, not a production timing library.

## Status

This is the initial public source snapshot. No prebuilt binaries, third-party app packages, or original private history are included. The public snapshot has not been built or run on an iOS device. There is no claimed production adoption or compatibility guarantee.

## Development

- `ClockSpeed.mm`: prototype source, including the clock calculations and in-process integration.
- `Makefile`: existing Theos build configuration adapted for the source snapshot.
- [Issues](https://github.com/yayoi325/ClockSpeed-OSS/issues): report reproducible issues from test apps you control, with OS version and expected versus observed timing. Do not post credentials or third-party application files.
- Primary maintainer: [@yayoi325](https://github.com/yayoi325).

## License

ClockSpeed-specific code is MIT licensed. The embedded fishhook-derived symbol rebinding code retains its upstream BSD-3-Clause terms. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
