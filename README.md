# SDSMAN for macOS

The System Deployment Services Manager of DISMTools as a native Mac program, based on [SDSMAN-Linux](https://github.com/CodingWonders/SDSMAN-Linux). It signs in, shows everything on the server with live updates, manages images, drivers, computers, pending devices, multicast transmissions and the server settings, and brings a Windows Deployment Services server over to SDS. The properties of an item open in a dialog: with a double click, ⌘I, or from the menus. Readers are offered nothing that changes something; they can open the property dialogs, but not edit them.

## Signing in and locking

- **User name and password**, **my Kerberos ticket** (get one with `kinit user@REALM`, and enter the full host name of the server, not its IP address) or **another Windows user** (NTLM). Signing in as another Windows user works on a real server. Kerberos has only been tested as far as "there is no ticket".
- A remembered password is in the login keychain. Before the program uses it, Touch ID or the password of the Mac is asked for. That check is made by the program; the keychain item itself is only bound to this program, as an item guarded by Touch ID needs a developer signature. After a new build, macOS may ask again whether the program may read it.
- The session locks after 10 minutes without input (Settings, ⌘,) or with ⌥⌘L, but not while a dialog is open or something is being transferred.

## Driver packs

**Add driver pack** takes a file of the Driver Pack Creator of DISMTools (`.dtdrvpak`), or downloads a pack from the catalogs of Dell, HP and Lenovo. It creates a driver group for each computer model. ZIP files with drivers are added with **Add drivers**. Both kinds of files can be dropped on the driver pages, and driver packages can be dragged onto a group in the sidebar.

Packs need 7-Zip, and those of Lenovo also innoextract:

```sh
brew install sevenzip innoextract
```

The catalogs of all three manufacturers have been read. Downloading and unpacking a complete pack of a manufacturer has not been tried yet.

## Migrating from WDS

**Session > Migrate data from WDS server** is available to administrators when the SDS server runs next to a running WDS server. The wizard reads WDS, lets you choose what to bring over, and lists every change before it makes any. WDS is only read, unless you choose to stop its service at the end. What SDS already has is skipped, so the wizard can run again. Stop ends the migration after the current step; quitting asks first, and the Mac stays awake meanwhile. The log can be saved at the end.

The migration has only been tested against the stand-in server, not with a real WDS server.

## Account picture

**Session > Change picture** sets a picture for the account that is signed in. It stays on this Mac, in `~/Library/Application Support/net.codingwonders.SdsManager/Pictures`, and is not sent to the server.

## Accessibility

Every control on the pages, in the main dialogs and in the migration wizard has a name for VoiceOver; this was checked by reading the accessibility tree, not by listening to VoiceOver. Status texts are dark enough to read on white, and always say in words what the color says.

## Build

It needs macOS 26 or later and the Command Line Tools with the macOS 26 SDK, or Xcode.

```sh
scripts/build.sh && open build/SDSMAN.app
```

`scripts/dmg.sh` puts the app into a disk image, in `build`, with the usual window for dragging it to Applications. The app is not notarized, so macOS blocks a downloaded copy until **Open Anyway** is clicked in System Settings > Privacy & Security.

`--server host[:port]` fills in the address of the server. The standard ports are 8352 with HTTPS and 8350 without.

## Certificates

A certificate that macOS does not trust is shown with its thumbprints before anything is sent. Trusting it is for that certificate on that server and port only. `defaults delete net.codingwonders.SdsManager trustedCertificates` forgets all of them.

## Tests

```sh
scripts/test.sh
```

They start the stand-in server of the Linux clients (with a few additions) themselves, and never touch another one. `SDSMAN_PICTURES=/some/folder` saves pictures of the windows. `scripts/mock.sh --port 18350` starts that server to try the program by hand: `admin` / `admin` or `reader` / `reader`, without HTTPS.

## Languages

`Resources/language/*.ini` are the files of the Windows program and `extra/` those of the Qt client, both unchanged. `mac/` has the texts that only this program needs; those translations have not been reviewed by native speakers.

GPL-3.0-or-later, like the original.
