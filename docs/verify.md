# Verifying a package

Each release publishes `podman_<version>_<arch>.deb` and `podman_<version>_<arch>.deb.sig`, an Ed25519 signature made with the Glyndor release key, plus a `components.txt` that lists the upstream versions it was built from, signed the same way (`components.txt.sig`). Releases after `6.2.1+r5` also publish the [rpm packages](packages.md), named `<name>-<version>-<revision>.glyndor.<id>.<arch>.rpm`, and the Arch Linux packages described below, and `SHA256SUMS`, with the sha256 of every package and of `components.txt`, each with its own `.sig` made the same way. The public key is in [`keyring/glyndor-release-ed25519.b64`](../keyring/glyndor-release-ed25519.b64).

`apt` verifies the archive signature automatically, so this is only needed when downloading a package by hand. There are two independent checks.

## Check the signature with OpenSSL

You need OpenSSL 3 and `curl`. The key file holds one raw 32-byte Ed25519 public key per line, in base64: one line today, two while a key is being replaced. It is printable ASCII with line feeds and nothing else, which every verifier of this repository and of the apt archive requires: a copy that picked up a carriage return or a byte-order mark on the way is not the published file, so fetch it again rather than edit it. The steps take the first line; during a replacement a package is good when either key verifies it, so repeat them with the second line if the first refuses. OpenSSL reads a PEM key, so the steps below wrap the raw key in the standard 12-byte DER header (`302a300506032b6570032100`, which is `MCowBQYDK2VwAyEA` in base64). Set `version` and `arch` to the release you downloaded, for example `6.2.0+r8` and `amd64`:

```bash
version='6.2.0+r8'; arch=amd64
deb="podman_${version}_${arch}.deb"

# the key from this repository, as a PEM file
key="$(curl -sSf https://raw.githubusercontent.com/Glyndor/podman/main/keyring/glyndor-release-ed25519.b64 | grep -v -e '^#' -e '^[[:space:]]*$' | head -n 1)"
{ echo '-----BEGIN PUBLIC KEY-----'
  printf 'MCowBQYDK2VwAyEA%s=\n' "$key"
  echo '-----END PUBLIC KEY-----'; } > glyndor-release.pem

# the release assets; a literal + in a tag is %2B in the URL
base="https://github.com/Glyndor/podman/releases/download/v${version/+/%2B}"
curl -sSfLO "$base/$deb" -O "$base/$deb.sig"

openssl pkeyutl -verify -pubin -inkey glyndor-release.pem -rawin -in "$deb" -sigfile "$deb.sig"
```

A good package prints `Signature Verified Successfully` and exits with status 0. A package that was changed by even one byte prints `Signature Verification Failure` and exits with status 1; do not install it.

The key is read from this repository, so this proves the package was signed by whoever holds the private key that matches it. To pin the key independently of GitHub, copy the file once and compare it against a copy you obtained from another channel.

## An rpm package, or the list of hashes

An rpm package and `SHA256SUMS` are checked exactly like the `.deb`: set `deb` to the name of the file, whatever it is, and run the last two commands above. The packages carry no rpm signature of their own: the repository that serves them signs each one when it admits it, so `rpm -K` on a file downloaded from a release does not check it, and `rpm -qip` shows what it says it is. To check several files at once, verify the signature of `SHA256SUMS` first and then compare the files you downloaded with it:

```bash
openssl pkeyutl -verify -pubin -inkey glyndor-release.pem -rawin -in SHA256SUMS -sigfile SHA256SUMS.sig
sha256sum --ignore-missing --check SHA256SUMS
```

## An Arch Linux package

Releases also publish the Arch packages, `podman-<version>-1-x86_64.pkg.tar.zst` and `podman-docker-<version>-1-any.pkg.tar.zst`, each with its `.sig` made with the same Ed25519 key, and both are listed in `SHA256SUMS`. Check them exactly like the `.deb`, with the same OpenSSL steps: set `deb` to the file name and run the signature check. Set `deb` to the file you downloaded, for example `podman-6.2.0+r8-1-x86_64.pkg.tar.zst`, and keep the `base` variable from above.

These packages have no ML-DSA-65 signature, and none will be added: the pacman channel has no ML-DSA key, so a `.pkg.tar.zst` is good when its Ed25519 signature verifies, and the release workflow refuses a `.mldsa65.sig` beside a package. `pacman` does not check the signature on install here; verify the file with OpenSSL first, then install it with `pacman -U`.

```bash
deb="podman-6.2.0+r8-1-x86_64.pkg.tar.zst"
curl -sSfLO "$base/$deb" -O "$base/$deb.sig"
openssl pkeyutl -verify -pubin -inkey glyndor-release.pem -rawin -in "$deb" -sigfile "$deb.sig"
gh attestation verify "$deb" --repo Glyndor/podman
```

## The second signature, when a release has one

Releases do not carry it yet. When they do, each signed file has a third file, such as `podman_<version>_<arch>.deb.mldsa65.sig`: an ML-DSA-65 (FIPS 204) signature over the same bytes, made with a second key whose public half will be in [`keyring/glyndor-release-mldsa65.b64`](../keyring/glyndor-release-mldsa65.b64). It is added beside the Ed25519 signature and never replaces it: a package that has it is good only when both verify. The second signature is not required yet. Until it is, a package without it is judged by its Ed25519 signature alone. Three things make it required, and any one is enough: the line `required` in [`keyring/second-signature-required`](../keyring/second-signature-required), the secret `GLYNDOR_RELEASE_MLDSA65_KEY` being set, and the newest release already carrying the second signature. While any of them holds, the release workflow refuses to publish a package without a second signature that verifies. Taking the line out of that file therefore does not retire the requirement while the secret is set or the newest release carries the signature.

Checking it needs OpenSSL 3.5 or later, which Debian 13 and Ubuntu 26.04 ship. Ubuntu 24.04 ships OpenSSL 3.0, which has no ML-DSA-65 and reports the algorithm as not supported, so the second signature cannot be checked there; the Ed25519 signature above still verifies on it. When it holds one, the key file holds a raw 1952-byte ML-DSA-65 public key in base64, and the steps below put the standard 22-byte DER header in front of it to get a key OpenSSL reads. The file has one key per line, and two during a key rotation; the steps take the first, and a package is good when either verifies it. With `deb` and `base` set as above:

```bash
key="$(curl -sSf https://raw.githubusercontent.com/Glyndor/podman/main/keyring/glyndor-release-mldsa65.b64 | grep -v -e '^#' -e '^[[:space:]]*$' | head -n 1)"
{ printf '\x30\x82\x07\xb2\x30\x0b\x06\x09\x60\x86\x48\x01\x65\x03\x04\x03\x12\x03\x82\x07\xa1\x00'
  printf '%s' "$key" | base64 -d; } | openssl pkey -pubin -inform DER -out glyndor-release-mldsa65.pem

curl -sSfLO "$base/$deb.mldsa65.sig"
openssl pkeyutl -verify -pubin -inkey glyndor-release-mldsa65.pem -rawin -in "$deb" -sigfile "$deb.mldsa65.sig"
```

The answers are the same two as for the first signature.

## Check the build provenance

Releases also carry a build provenance attestation, which says which workflow run of this repository built the package:

```bash
gh attestation verify "$deb" --repo Glyndor/podman
```
