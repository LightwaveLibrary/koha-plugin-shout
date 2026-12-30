<img src="brand/shout-icon.png" alt="Koha Shout's mascot calling through a megaphone" width="120">

# Koha Shout

Write a newsletter once and shout it to every Koha you look after. This is the free plugin that each
library installs. It receives posts from the [Koha Shout site](https://shout.lightwavelibrary.com) and
puts them in Koha's news.

- **In the news, where you choose.** The public catalog, the staff home page or both, for every branch or just some.
- **On time.** A post appears on its first day and comes down after its last.
- **In the reader's language.** A post can carry translations, and Koha shows the one that matches.
- **With a sticky note.** A post can bring a note for the staff home page, where
  [Koha Yellow Sticky](https://github.com/LightwaveLibrary/koha-plugin-yellow-sticky) 0.4.0 or later is turned on.
  Everywhere else the post arrives by itself.
- **You stay in charge.** Only organizations you connect can post, and you can remove any of them. What your staff
  delete stays deleted.

The plugin's own pages are in English, Spanish, French, Welsh, Scottish Gaelic and Irish.

## Install

You need Koha 24.05 or later with plugins turned on (`enable_plugins` in `koha-conf.xml`).

1. Download the newest `.kpz` from [Releases](https://github.com/LightwaveLibrary/koha-plugin-shout/releases/latest).
2. In Koha, go to Administration › Manage plugins › Upload plugin, and choose the file. Then restart Koha.
3. Open Actions › Configure and click **Connect**. You get an app ID and a one-time code.
4. Sign in to the [Koha Shout site](https://shout.lightwavelibrary.com), click **Add Client** and paste both.

**Post a test** on the same page puts up a post that only staff see, without the site.

To update, upload the newer `.kpz` over the old one and restart Koha. The connection is kept.

## Good to know

- **How posts arrive.** The site gives the plugin a signed nudge, and the plugin fetches what is waiting. It also
  checks every night, so make sure Koha's `plugins_nightly.pl` job runs. Your Koha needs to reach the site over https.
- **What the site learns.** Your library's name, catalog address, Koha and plugin versions, languages, branch names and
  codes, and whether Koha Yellow Sticky is on. Nothing about patrons or loans is sent.
- **News positions.** A new post gets position 0, so it comes first. The other news is numbered from 1 up in the order it
  already had.
- **Uninstalling** leaves published posts in the news and gives the library's own news its old positions back.

How the plugin and the site talk is in [docs/protocol.md](docs/protocol.md).

## Develop

    cd plugin
    prove -I. -It/lib t/    # no Koha needed; t/koha.t and t/api.t are skipped
    ./build.sh              # makes dist/koha-shout-<version>.kpz

`t/koha.t` and `t/api.t` run the plugin inside a real Koha. They add and delete news, so use a scratch
database only: set `KOHA_CONF`, put Koha's source and this folder (as a full path) on the
include path, and set `SHOUT_TEST_KOHA=1`. Add Koha Yellow Sticky's `plugin/` folder to the path to
test sticky notes too. Last run against Koha 24.05, 25.05, 25.11, 26.05.04 and 26.11.

Every push builds the `.kpz` and attaches it to its run under
[Actions](https://github.com/LightwaveLibrary/koha-plugin-shout/actions/workflows/build.yml). To publish a release,
raise the version with `scripts/set-version.sh`, describe it in [CHANGELOG.md](CHANGELOG.md), push, and run the
**release** workflow.

## License

GNU General Public License, version 3 or later, the same as Koha. See [LICENSE](LICENSE).
