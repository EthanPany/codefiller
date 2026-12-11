<p align="center"><img src="icon/icon_1024.png" width="128" alt="CodeFiller icon"></p>

# CodeFiller

[![CI](https://github.com/EthanPany/codefiller/actions/workflows/ci.yml/badge.svg)](https://github.com/EthanPany/codefiller/actions/workflows/ci.yml)

If you use iCloud Passwords in Chrome or another Chromium browser, you've seen this: every time the browser restarts, the extension locks, macOS shows a 6-digit code, and you type it into the extension popup by hand. Over and over.

CodeFiller is a small menu bar app that does the typing for you. When the code dialog shows up, it reads the code and fills it into the extension popup.

## How it works

1. While your browser is in front, it checks the window list for Apple's password dialog. Any other time it does nothing.
2. When the dialog appears, it takes a screenshot of just that window and reads it with Apple's Vision OCR.
3. If the text says "verification code" and has a 6-digit number, it finds the code boxes in the extension popup (through Accessibility), clicks the first one, and types the digits.

Nothing leaves your Mac. No network calls, no code stored anywhere.

Idle, it uses about 0% CPU and ~8 MB of memory.

## Install

Needs macOS 14 or later.

**Download:** grab the zip from [Releases](https://github.com/EthanPany/codefiller/releases/latest), unzip, and move `CodeFiller.app` to Applications. It isn't notarized, so clear the quarantine flag once:

```sh
xattr -dr com.apple.quarantine /Applications/CodeFiller.app
```

**Or build it yourself** (needs the Xcode command line tools, `xcode-select --install`):

```sh
git clone https://github.com/EthanPany/codefiller.git
cd codefiller
./setup-signing.sh   # optional, keeps permissions across rebuilds
./build.sh
cp -R CodeFiller.app /Applications/
open /Applications/CodeFiller.app
```

The settings window opens. Give CodeFiller **Screen Recording** and **Accessibility** in System Settings, then hit **Relaunch**.

## Settings

- **Browsers to fill**: pick one or more. It tries whichever you used last first.
- **Click Done** on Apple's dialog after filling (off by default).
- **Show in menu bar**: turn it off and the app runs fully in the background. Open it again from Applications to get the settings back.
- **Open at login**.

## If it doesn't fill

Check the log at `~/Library/Logs/CodeFiller.log`. There are also a few debug modes:

```sh
/Applications/CodeFiller.app/Contents/MacOS/CodeFiller --list      # who owns each window on screen
/Applications/CodeFiller.app/Contents/MacOS/CodeFiller --ax        # which code box it would click
/Applications/CodeFiller.app/Contents/MacOS/CodeFiller --test x.png  # OCR an image
```

## Notes

- This only automates typing on your own machine. The code still comes from Apple's dialog, so it doesn't bypass anything; it just saves you the typing.
- Built for a Chromium browser with the iCloud Passwords extension. It should work with Chrome, Edge, Brave, Arc and friends, but I've mostly used it with one.
- Without `setup-signing.sh`, the app is ad hoc signed and macOS asks for permissions again after each rebuild.

## Contributing

PRs welcome. `main` is protected: open a PR, CI has to pass (build + `tests/run.sh`), and it gets squash merged. Releases are cut by pushing a `v*` tag.

## License

MIT
