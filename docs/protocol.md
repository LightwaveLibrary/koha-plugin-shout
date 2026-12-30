# How the plugin and the master site talk

Everything is JSON over https. Every request is signed with the client's own key; see
`Shout/Sign.pm` for the exact text that is signed and `t/pairing.t` for a known signature.
Messages more than 5 minutes old, or with a nonce already seen, must be refused.

## Plugin to master site

All are `POST`, under `/api/client/v1`.

| Path | Sends | Gets back |
|---|---|---|
| `/register` | `key`, `code`, `minutes`, and the details below | `{}` |
| `/sync` | the details below, and `notes: [{post_id, note}]` with each live sticky note's status | `organizations: [{id, name}]`, `deliveries: [...]`, `more: true` if there are others |
| `/results` | `results: [{delivery_id, ok, branches: [{branch, status}], note}` or `{delivery_id, ok: false, reason}]` | `{}` |
| `/organizations/remove` | `id` | `{}` |

- Details: `name`, `opac_url`, `koha_version`, `plugin_version`, `languages`, `branches: [{code, name}]`,
  and `sticky`: whether Koha Yellow Sticky is on, `yes`, `no` or `old` (before 0.4.0, so it can't take notes).
- `register` is called for every new code. The first call for an app ID sets its key. After that,
  `key` must match the stored one, and the signature must be made with it.
- A code works once, for `minutes` minutes, and locks after 5 wrong tries.
- Answer 401 or 403 to refuse a client and 429 to slow it down.

A delivery is either

    { delivery_id, action: "publish", post_id, revision, where: "opac"|"staff"|"both",
      start: "YYYY-MM-DD", end: "YYYY-MM-DD" or null, branches: [""] for all or ["CODE", ...],
      contents: [{ lang: "default", title, html }, { lang: "es", title, html }] }

or `{ delivery_id, action: "withdraw", post_id }`. `post_id` is a lower-case UUID, and `revision`
must go up with every edit. Branches left out of a new revision lose the post.

Any of the contents can also have `note`, plain text of up to 500 characters: a sticky note for the
staff home page. The post has a note only if the `default` one does. Plugins before 0.2.0 ignore it.

Branch statuses: `published`, `withdrawn`, `unknown_branch`, `deleted_here` (staff deleted it in
Koha, so it is not put back).

Note statuses: `posted`, `peeled` (staff took it off, so it is not put back), `full` (ten notes are up),
`none` (no Yellow Sticky), `old`, `failed`. The last four are tried again at every sync while the post is live.
`note` is left out of the results for a post without one.

## Master site to plugin

`POST <Koha>/api/v1/contrib/shout/notice` with body `{}` and the same signature headers, signed over
the path `/api/v1/contrib/shout/notice`. It only tells the plugin to sync. The plugin also syncs every night.
