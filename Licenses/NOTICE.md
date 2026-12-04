# Third-party software in OverLap Recorder

OverLap Recorder runs two separate programs, shipped inside the app in `Contents/Helpers/` and started as child
processes. They talk to the Recorder only through pipes. They are free software under the GNU General Public License
version 2 (`GPL-2.0.txt`); you may redistribute and modify them under its terms.

- **kp_live**, from kepyur by gilankpam, https://github.com/gilankpam/kepyur, commit
  eb0169fdcf73aea1a1363a5a7cc9d9e962942c8c, GPL-2.0, with the changes in `kepyur-macos.patch` (macOS build, framed
  output, live retune). It includes **wifi-sdr** (GPL-2.0-only) and parts of **devourer** (GPL-2.0, some files
  BSD-3-Clause-Clear).
- **wsdr_usbmode**, from wifi-sdr (a submodule of kepyur at that commit), GPL-2.0-only, unchanged.
- **libusb** 1.0, https://libusb.info, GNU Lesser General Public License version 2.1 (`LGPL-2.1.txt`), linked
  dynamically by both helpers (`Contents/Helpers/libusb-1.0.0.dylib`); you may replace it with your own build.

Complete corresponding source: the upstream repositories above at that commit, plus `kepyur-macos.patch` (bundled in
this folder). Build steps: `receiver/build.sh` in https://github.com/juliensnz/overlap-recorder. A written offer to provide the
source on request, valid for three years, stands for anyone who received these binaries.
