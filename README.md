# KernelEx Floppy packaging script
This repo contains a `package.ps1` Powershell script to generate three floppies
that when used together can assemble a (mostly) complete KernelEx installation
on Windows 98/ME. After running the package.ps1 script the build folder should
contain those three floppies:
 * KernelEx_BASE.img
 * KernelEx_GDIPLUS.img
 * KernelEx_WINXP_DLLS.img

`KernelEx_GDIPLUS` is packaged apart from WINXP_DLLS because it well.. couldn't fit.
Don't worry about unicows either; its in BASE!

Thank you for the people who made `CABEXT.exe` (as Win98 EXTRACT doesnt support
LFN properly), `DOSLFN.com` for said LFN support, `4DOS.COM` for the install
script, and `bfi.exe` to support making the floppies in the first place.