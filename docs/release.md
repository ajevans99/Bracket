# Releases

A version of Bracket goes out two ways:

- **Outside the App Store,** for Mac: a zip on
  [GitHub Releases](https://github.com/ajevans99/Bracket/releases), signed with Developer ID and
  notarized by Apple, and a Homebrew cask in
  [ajevans99/homebrew-tap](https://github.com/ajevans99/homebrew-tap).
- **Through TestFlight and the App Store,** for Mac, iPhone and iPad, and Apple Vision Pro.

## Release a version

1. On `main`, set `MARKETING_VERSION` in `Config/Project.xcconfig`, and push.
2. Build the Mac download on your Mac and put it in a draft release. This takes about two minutes:

   ```sh
   export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
   Scripts/release/mac.sh --draft
   ```

3. Open the draft it links to, write what's new, try the app, and choose **Publish release**. That
   tags the commit.
4. The tag starts [`release.yml`](../.github/workflows/release.yml), which tests the engine, builds,
   signs, and sends all three platforms to TestFlight. It skips that until the
   [key is set up](#for-testflight-from-github). Until then,
   [send the builds from your Mac](#send-builds-to-testflight-from-your-mac).
5. When App Store Connect finishes processing the builds, try them in TestFlight.
6. For the App Store, open the version in App Store Connect, choose the build for each platform, and
   submit it for review. [app-store.md](app-store.md) has the text.

Homebrew needs nothing else. Every hour, the tap looks for new releases, checks that the app installs
on a clean Mac, and updates the cask. To do it right away:

```sh
gh workflow run update.yml -R ajevans99/homebrew-tap
```

If you find a problem in a draft, fix it, push, and run the script again; it replaces the draft. Once
a release is published, people may have it, so raise the version instead.

A tag such as `v1.0.0-beta.1` sends another build of 1.0.0 to TestFlight, without a GitHub release.

## Build numbers

The Mac download's build number is the number of commits, so "1.0.0 (16)" in a bug report says which
commit it's from.

In TestFlight it's the workflow's run and attempt, such as `12.1`, so running a failed release again
works. Don't rename `release.yml`, which would restart the count.

## Set up once

### For the Mac download

It's built on a Mac rather than in CI, so GitHub holds no certificate. You need:

- **A release version of Xcode**, such as 27.1. The scripts refuse a beta.
- **The Atlas Apps account** in **Xcode > Settings > Apple Accounts**. Xcode notarizes with it.
- **A Developer ID Application certificate** in your keychain. To make one, select the team there and
  choose **Manage Certificates… > + > Developer ID Application**. Only the Account Holder can, and
  it lasts five years.
- **[GitHub CLI](https://cli.github.com)**, signed in, for `--draft`.

### For TestFlight from GitHub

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

The environment accepts only `v*` tags and `main`. To check signing without uploading, run the
workflow by hand from **Actions > Release**.

### For View JSON

On iPhone, iPad, and Apple Vision Pro, Bracket and its View JSON action share an App Group. Xcode registers what
they need with Apple the first time it signs them:

| Identifier | For |
|---|---|
| `us.atlasapps.apps.bracket` | Bracket |
| `us.atlasapps.apps.bracket.view-json` | View JSON |
| `group.us.atlasapps.apps.bracket` | The App Group, which both identifiers use |

If exporting fails because a profile doesn't have the App Group, add these in **Certificates, Identifiers &
Profiles**, turn on App Groups for the first two, and choose the group for each.

## Send builds to TestFlight from your Mac

With the Atlas Apps account in **Xcode > Settings > Apple Accounts**:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
Scripts/release/appstore.sh --build-number 1.1            # packages in .build/release
Scripts/release/appstore.sh --build-number 1.1 --upload   # or send them to TestFlight
```

App Store Connect rejects builds from a beta Xcode, and build numbers it already has.
