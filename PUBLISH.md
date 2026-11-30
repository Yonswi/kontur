# Publish Kontur on GitHub

The release folder is `dist/`. To regenerate the source archive, run `Scripts/package-public-source.sh dist/Kontur-0.6.1-source.zip` with Gitleaks installed. The script stages the public files and scans them before it writes the archive. Start with a **Private** repository while reviewing everything.

## 1. Push Clean Source Code

1. Create an empty repository on [GitHub New Repository](https://github.com/new) (for example `kontur`) without initializing README, `.gitignore`, or License on GitHub (this archive already provides them).
2. Use a public pseudonym for the GitHub profile and the commit author and committer names. Copy your GitHub noreply email in [GitHub Email Settings](https://github.com/settings/emails) and keep **"Block command line pushes that expose my email"** enabled. GitHub displays your public account and repository names to users.
3. Unpack and push from a clean directory:

```sh
mkdir "$HOME/kontur-public"
cd "$HOME/kontur-public"
unzip -n '/path/to/Kontur-0.6.1-source.zip'
git init -b main
git config --local user.name 'YOUR PUBLIC PSEUDONYM'
git config --local user.email 'YOUR GITHUB NOREPLY ADDRESS'
git config --local commit.gpgsign false
git add -- .gitattributes .gitignore LICENSE README.md PRIVACY.md TERMS.md SECURITY.md THIRD_PARTY.md RELEASE.md CHANGELOG.md PUBLISH.md Sources Scripts NetworkHelper Vendor docs/kontur-cover.png
git diff --cached --name-only
git var GIT_AUTHOR_IDENT
git var GIT_COMMITTER_IDENT
TZ=UTC git commit -m "Kontur 0.6.1"
git remote add origin 'https://github.com/YOUR-PUBLIC-USERNAME/kontur.git'
git push -u origin main
```

## 2. Publish the DMG Installer as a GitHub Release

Instead of committing large binary `.dmg` files into Git history, attach them directly to **GitHub Releases**:

1. Use the release files from `dist/`. To regenerate them in a fresh checkout, run:
   ```sh
   Scripts/build.sh
   Scripts/package-public-source.sh dist/Kontur-0.6.1-source.zip
   Scripts/package-dmg.sh dist/Kontur.app dist/Kontur-0.6.1.dmg
   (cd dist && shasum -a 256 Kontur-0.6.1.dmg Kontur-0.6.1-source.zip > Kontur-0.6.1.sha256)
   ```
   Verify the files with `(cd dist && shasum -a 256 -c Kontur-0.6.1.sha256)`.
2. On GitHub open **Releases → Draft a new release**, tag `v0.6.1`.
3. Upload `dist/Kontur-0.6.1.dmg`, `dist/Kontur-0.6.1-source.zip`, and `dist/Kontur-0.6.1.sha256` as release assets.
4. State in the release notes: Apple Silicon (`arm64`), macOS 13+, ad-hoc local signature (first-launch Gatekeeper instruction in README), and the SHA-256 checksums.
5. Enable **Security → Advisories → Private vulnerability reporting** in repository settings before switching the repository to **Public**.
