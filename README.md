# cdesk-beta-dist

macOS arm64 distribution channel.

## Requirements

- macOS 13.0 or later
- Apple Silicon (`arm64`)

## Install

```bash
curl -q -fsSL --max-redirs 0 --proto '=https' https://raw.githubusercontent.com/Sental-Hu/cdesk-beta-dist/main/install.sh | bash
```

Use only the official URL above. The installer verifies the release signature and package SHA-256 before extraction.

## Notes

- Installs into `/Applications` without modifying existing user data.
- Re-running the command updates an existing installation in place.
