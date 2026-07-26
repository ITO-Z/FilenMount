# FilenMount

macOS menu-bar app that mounts [Filen](https://filen.io) cloud storage as a local drive via rclone.

## Prerequisites

- macOS 12.0 or later
- [macFUSE](https://osxfuse.github.io/) installed
- A [Filen](https://filen.io) account

## Building

No Xcode required. Just run:

```bash
make          # builds build/FilenMount.app (Universal binary)
make run      # builds and launches the app
make install  # copies to /Applications and launches
make clean    # removes build artifacts
```

## Usage

1. Launch the app — a menu-bar icon appears
2. Click the icon and open **Settings**
3. Click **Connect** and enter your Filen email, password, and API key
   - Obtain the API key by running `filen export-api-key` with the [Filen CLI](https://docs.filen.io/cli/)
4. rclone is downloaded and installed automatically on first connect
5. Your Filen drive mounts and appears in Finder
6. Click **Open in Finder** to access it, or **Unmount** to detach

## License

MIT
