# FileBrowserQuantum for WD My Cloud OS5

Development wrapper for upstream File Browser Quantum v2.1.0-stable (487e52a), initially targeting WD My Cloud EX4100 (armhf).

Planned defaults: port 8080, runtime user nobody, Public share only, persistent data in Nas_Prog/_FileBrowserQuantum. The official ARMv7 executable must be decompressed with UPX on the build host before packaging. No source compilation is required.

Status: development; no validated installer yet. Quantum accounts are independent of WD accounts. Per-user source isolation, symlink handling, SMB interoperability and HTTPS remain to be validated. Do not expose the development HTTP service to the Internet.
