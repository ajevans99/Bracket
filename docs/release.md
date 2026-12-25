# Releases

Pushing a version tag builds Bracket for Mac, iPhone and iPad, and Apple Vision Pro, and sends all
three to TestFlight. Releasing to the App Store is a separate step you take in App Store Connect.

## Release a version

1. On `main`, set `MARKETING_VERSION` in `Config/Project.xcconfig`, and push.
2. Tag that commit, or publish a GitHub release with a new tag:

   ```sh
   git tag v1.0.0 && git push origin v1.0.0
   ```

3. [`release.yml`](../.github/workflows/release.yml) tests the engine, builds, signs, uploads, and
   creates the GitHub release if there isn't one.
4. When App Store Connect finishes processing the builds, try them in TestFlight.
5. For the App Store, open the version in App Store Connect, choose the build for each platform, and
   submit it for review. [app-store.md](app-store.md) has the text.

A tag such as `v1.0.0-beta.1` sends another build of 1.0.0 and marks the GitHub release as a
prerelease. The build number is the workflow's run and attempt, such as `12.1`, so running a failed
release again works. Don't rename `release.yml`, which would restart the count.

To check signing without uploading, run the workflow by hand from **Actions > Release**.

## Set up once

Apple holds the distribution certificate and signs in the cloud, so there's no certificate to export
or renew. The workflow needs only an API key.

1. In App Store Connect, go to **Users and Access > Integrations > App Store Connect API > Team
   Keys** and add a key with the **Admin** role, which cloud signing requires. Download it; you can
   only do that once.
2. Add three secrets to the repository's `release` environment:

   ```sh
   gh secret set ASC_KEY_ID --env release --repo ajevans99/Bracket
   gh secret set ASC_ISSUER_ID --env release --repo ajevans99/Bracket
   gh secret set ASC_KEY_P8 --env release --repo ajevans99/Bracket < AuthKey_XXXXXXXXXX.p8
   ```

The environment accepts only `v*` tags and `main`.

## Release from your Mac

With the Atlas Apps account in **Xcode > Settings > Apple Accounts**:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
Scripts/release/appstore.sh --build-number 1.1            # packages in .build/release
Scripts/release/appstore.sh --build-number 1.1 --upload   # or send them to TestFlight
```

App Store Connect rejects builds from a beta Xcode, and build numbers it already has.
