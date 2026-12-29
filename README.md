# Koha Shout

The free client plugin for Koha Shout. It receives newsletters from a Koha Shout master site
and publishes them as Koha news. Requires Koha 24.05 or later.

**Status: early development.** The app ID, key, one-time code and message signing are written
and tested. Connecting to a master site and publishing posts are not built yet.

    cd plugin
    prove -I. -It/lib t/    # no Koha needed
    ./build.sh              # writes dist/koha-shout-<version>.kpz

## License

GNU General Public License, version 3 or later, the same as Koha. See [LICENSE](LICENSE).
