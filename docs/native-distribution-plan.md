# Distributing the Swift and Kotlin SDKs to other developers

Status: plan, 2026-12-29. Nothing here is done yet.
Goal: a native iOS or Android developer adds one dependency line, with no access to the private repository.

## Where we are
- **JS / Expo:** public on npm (`@smallharbor/analytics@0.4.0`, MIT). Done.
- **Swift:** `Package.swift` is already at the repo root (`ios/Sources/SmallharborAnalytics`), tags `0.1.0` to `0.3.1` exist. Swift Package Manager resolves a package from a git URL and tag, so it works for others **only if the repository is public** (the Docs snippet uses an SSH URL that only you can clone).
- **Kotlin:** `android/analytics` has `maven-publish` configured (`app.smallharbor:analytics:0.3.1`) but publishes only to the local Maven cache (`publishToMavenLocal`). Nothing is on a public repository.
- **Versions are out of step:** JS is 0.4.0; the native SDKs and Docs say 0.3.1. The native retry logic (Kotlin) added after 0.3.1 is untagged.

## Audit before making the repository public (done, read-only)
- Searched all 35 commits for service keys, JWTs, app keys (`shk_`), your Supabase project refs, your email, and the Play push token: **0 hits**.
- One private-key pattern exists in `supabase/functions/play-notifications/play_test.ts`: it is generated at test time (`crypto.subtle.generateKey`), not a real key.
- `service_role` appears only in SQL `grant ... to service_role` lines and in the CLI reading the user's own keys.
- No env files, keystores or service-account JSON are tracked. `dashboard/.env.example` holds placeholders.
- **Missing:** a `LICENSE` file at the repo root (the npm packages declare MIT but the repository has no license text, so the native code has no stated license).
- Not checked: other people's data inside docs (only `docs/hosted-plan.md`, `purchases-design.md`, `quickstart-purchases.md`), and a final human read of the git history before flipping the switch.

## Options

### Swift
| Option | Effort | Notes |
|---|---|---|
| **A. Make `smallharbor-analytics` public** | Minutes (after the audit) | Developers add `https://github.com/gheorghe96/smallharbor-analytics` with a version tag. The repo also contains the dashboard, the CLI and the backend, which become public too. |
| B. Separate small public repo for the Swift package | Hours, plus a sync process | Public surface limited to the SDK. Needs a release script that mirrors the folder and keeps tags aligned. |

### Kotlin
| Option | Effort | Notes |
|---|---|---|
| **A. JitPack** (builds from a public GitHub repo tag) | Low | No account setup, coordinates become `com.github.gheorghe96:smallharbor-analytics:<tag>`. Our Gradle project sits in `android/`, so it needs a small `jitpack.yml` or root wrapper to build. Builds on first request. Unverified here: confirm current JitPack behaviour for a subfolder project before relying on it. |
| B. **Maven Central** (Sonatype Central Portal) | Medium, one-time | Keeps `app.smallharbor:analytics`. Needs namespace verification (a DNS TXT record on `smallharbor.app`, which you control), a GPG signing key, and Portal credentials, which only you can create. After setup each release is a Gradle command. Best long-term. Unverified here: current Central Portal requirements. |
| C. GitHub Packages | Low | Even public packages need a GitHub token to download, so it is a poor fit for strangers. Not recommended. |

## Recommendation
1. **Add `LICENSE` (MIT)** and make the repository public after one final read of the history (Swift option A, Kotlin needs the public repo anyway).
2. **Swift:** tag a new release and switch the Docs snippet to the public HTTPS URL. Done at that point.
3. **Kotlin:** start with JitPack so it works the same day; move to Maven Central later if you want the `app.smallharbor` coordinates (the artifact name would change, so tell users once).
4. **Align versions:** cut `0.4.0` for Swift and Kotlin so all three SDKs match, bump `build.gradle.kts`, tag, and update every snippet (Docs page, `docs/quickstart-purchases.md`).
5. **Add a "try it" check:** a fresh Xcode project and a fresh Android project that depend only on the public coordinates, built from scratch, before announcing.

## Decisions needed from you
1. **Is it OK to make the whole repository public?** (It includes the dashboard, CLI, backend and design docs.) If not, choose the separate SDK repos option (Swift B) and I add a release script.
2. **Kotlin route:** JitPack now, Maven Central, or both.
3. **License:** MIT, matching the npm packages.
4. **Release number:** call the native SDKs `0.4.0` to match JS.

## What only you can do
Flip the repository to public in GitHub settings, create the Maven Central account, namespace DNS record and signing key (if chosen), and publish to any registry that needs your login.
