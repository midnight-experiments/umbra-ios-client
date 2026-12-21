# Running the app

The library's build, the simulator, an iPhone, the default servers and a server of one's own. Every setting is in
[configuration.md](configuration.md).

`scripts/build-library.sh` builds the library with its prover (`RUST_CLIENT` names another clone) and copies the two
build outputs in: `Frameworks/ps_clientFFI.xcframework` and `Sources/PsClient/ps_client.swift`. Neither is committed.

**On the simulator**: `scripts/app.sh` generates the Xcode project, builds the app (Debug), installs it on a booted
simulator and launches it.

```sh
xcrun simctl boot "iPhone 17"
scripts/app.sh                                        # SIMULATOR names another simulator, by name or UDID
CONFIGURATION=Release scripts/app.sh
```

**On an iPhone** (connected, unlocked, trusted, in Developer Mode): `scripts/run-device.sh` builds the Release app,
signs it automatically with the team given (which registers the identifier `local.umbradb.pir-wallet` with that team),
installs it and launches it.

```sh
DEVELOPMENT_TEAM=<team identifier> scripts/run-device.sh
```

**The default servers** are public Preprod servers, over TLS, so a wallet syncs with no address typed:

| | Default |
|---|---|
| UmbraDB server | `https://preprod-umbradb.zkdojo.com` |
| Midnight node | `wss://preprod-rpc.zkdojo.com` |
| Proving material | `https://srs.midnight.network/` |

A server of one's own is typed in Config, or set as a build's default (`SERVER` and `NODE` of
`scripts/run-device.sh`; `UMBRA_DEFAULT_SERVER` and `UMBRA_DEFAULT_NODE` in `App/project.yml`). Plain HTTP is allowed
to local addresses only. UmbraDB's
[reaching-a-server.md](https://github.com/midnightntwrk/umbradb/blob/main/docs/private-sync/reaching-a-server.md) says
how to run a server.
