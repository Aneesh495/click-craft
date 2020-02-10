# Verify a release package

Download an archive and `SHA256SUMS` from the release and verify its digest. The macOS, Windows, and Ubuntu archives also have GitHub Actions build attestations for preview 4 and later. Verify the archive and bind it to the release workflow and exact tag with GitHub CLI.

```sh
tag=v0.1.0-preview.4
gh attestation verify Click-Craft-macos-arm64.zip \
  --repo Aneesh495/click-craft \
  --signer-workflow Aneesh495/click-craft/.github/workflows/release.yml \
  --source-ref "refs/tags/$tag" \
  --source-digest "$(git rev-parse "$tag^{commit}")" \
  --deny-self-hosted-runners
```

Use the Windows or Ubuntu archive filename for its check. The attestation covers the archive produced by the hosted release job. The evidence archive is covered by the release checksum manifest. macOS uses an ad hoc application signature. Developer ID signing and notarization remain open. [GitHub artifact attestation guidance](https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/use-artifact-attestations)
