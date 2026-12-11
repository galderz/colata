# Variants

A variant names everything that distinguishes one build and run from another. `build.sh --variant <name>` and
`run-benchmark.sh --variant <name>` read `<name>.env` from this folder. Compare two variants that differ in one
key only; `compare.sh` warns when they differ in more.

| Key | Meaning |
| --- | --- |
| `HIBERNATE_REF` | Commit, tag or branch in `~/src/hibernate-orm`. Empty: the tag matching `<hibernate-orm.version>` in Quarkus' `pom.xml` at `QUARKUS_REF`. Only committed state is built. |
| `QUARKUS_REF` | Commit, tag or branch in `~/src/quarkus`. `HEAD` is that checkout's current commit. |
| `LIB_PREVIEW` | `true`: compile Hibernate and the Quarkus modules that compile against it with `--enable-preview`. Needed for value classes in Hibernate. |
| `APP_PREVIEW` | `true`: compile the benchmark app with `--release 28 --enable-preview` (pre-reorg `--with-vc`). |
| `RUN_PREVIEW` | `true`: run the app JVM with `--enable-preview` (pre-reorg `--with-preview`). |
| `VALUE_CLASSES` | Comma-separated classes that must be value classes after the build (checked by `build.sh`). |
| `IDENTITY_CLASSES` | Comma-separated classes that must be identity classes after the build. |
| `WATCH_CLASSES` | Comma-separated classes that `compare.sh` lists first. |

`LIB_PREVIEW=true` requires `APP_PREVIEW=true` and `RUN_PREVIEW=true`: an app compiled against preview class files
must itself be compiled and run with preview.

A change variant, e.g. `hib-vc-entitykey.env`:

```sh
HIBERNATE_REF=topic.vc-entitykey      # your branch in ~/src/hibernate-orm, committed
QUARKUS_REF=HEAD
LIB_PREVIEW=true
APP_PREVIEW=true
RUN_PREVIEW=true
VALUE_CLASSES=org.hibernate.engine.spi.EntityKey
IDENTITY_CLASSES=
WATCH_CLASSES=org.hibernate.engine.spi.EntityKey,java.lang.Integer,java.lang.Long,java.lang.Boolean
```

Its baseline is `baseline.env` with the same `QUARKUS_REF`, and with the change's `VALUE_CLASSES` listed under
`IDENTITY_CLASSES`.
