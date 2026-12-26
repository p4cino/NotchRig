# Homebrew Cask for Notch Hub

`Casks/notch-hub.rb` is the **source template** for the Notch Hub cask. It is not
installable from this repository directly, because Homebrew resolves casks from the
`Casks/` directory at the root of a tap repository.

The committed `sha256` is an all-zero placeholder on purpose. The release workflow
(`.github/workflows/release.yml`) renders a ready-to-publish `notch-hub.rb` with the real
version and SHA-256 for every **stable** release (pre-releases are rejected by
`Scripts/update_cask.py`) and attaches it to the GitHub Release as `notch-hub.rb`.

## Publishing to a tap (manual, one-time setup + per release)

1. Create a tap repository, e.g. `p4cino/homebrew-tap`, containing a root `Casks/` directory.
2. After a stable release, download `notch-hub.rb` from the release assets and commit it to
   `Casks/notch-hub.rb` in the tap.
3. Users then install with:

   ```sh
   brew install --cask p4cino/tap/notch-hub
   ```

Automating step 2 (pushing to the tap from CI) would require a narrowly scoped token for the
tap repository and is intentionally left out of this workflow, which only holds
`contents: write` on this repository.

## Updating the cask locally

```sh
python3 Scripts/update_cask.py --version 0.1.0 --dmg dist/NotchHub-0.1.0-arm64.dmg --output /tmp/notch-hub.rb
ruby -c /tmp/notch-hub.rb
```

Builds are ad-hoc signed and not notarized, so macOS Gatekeeper will prompt on first launch.
