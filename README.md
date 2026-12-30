# Koha Shout

The free client plugin for Koha Shout. It receives newsletters from a Koha Shout master site
and publishes them as Koha news. Requires Koha 24.05 or later.

**Status: early development.** The plugin can publish, edit and take down Koha news, and its
settings page can put up a test post. The master site it connects to is not built yet.

## Install

1. Build `dist/koha-shout-<version>.kpz` with `plugin/build.sh`.
2. In Koha: Administration › Manage plugins › Upload plugin. Plugins must be on
   (`enable_plugins` in `koha-conf.xml`).
3. Open the plugin's settings with Actions › Configure.

Uninstalling leaves published news in Koha. How the plugin and the master site talk is in
[docs/protocol.md](docs/protocol.md).

## Develop

    cd plugin
    prove -I. -It/lib t/    # no Koha needed; t/koha.t and t/api.t are skipped

`t/koha.t` and `t/api.t` run the plugin inside a real Koha. They add and delete news, so use a scratch
database only: set `KOHA_CONF`, put Koha's source and this folder (as a full path) on the
include path, and set `SHOUT_TEST_KOHA=1`. Last run against Koha 24.05, 25.05 and 26.11 (`t/api.t`: 25.05).

## License

GNU General Public License, version 3 or later, the same as Koha. See [LICENSE](LICENSE).
