# Steinblick

Steinblick keeps a history of what's on tap at bars and bottle shops. It reads
each venue's public tap list, saves what it finds, and records when beers go on
and off tap and how full their kegs are.

The first venue is [The Bier Stein](https://thebierstein.com/) in Eugene, Oregon.

## For site operators

Steinblick identifies itself with this user agent:

    steinblick/<version> (+https://github.com/clmay/steinblick)

Requests sent while Steinblick is being developed say `dev; ` before the link.
Either way, your `robots.txt` rules for `steinblick` apply.

Steinblick follows every site's `robots.txt`
([RFC 9309](https://www.rfc-editor.org/rfc/rfc9309)):

- It reads `robots.txt` before it first polls a site, and again at least once a
  day, and never fetches a page it disallows. If `robots.txt` can't be reached,
  it fetches nothing else until it can.
- If a venue lists its hours of operation, it polls only while the venue is
  open, and in the hour before it opens and the hour after it closes: at most
  once a minute while it's open, and on the 10-minute marks of the hours on
  either side (11:00, 11:10, … 12:00 for a noon opening). It reads the hours
  from the venue's own page, at most once a day. Until it knows them, it polls
  at most once a minute at any hour.
- It never sends a request, `robots.txt` included, sooner after the last one
  than the site's `Crawl-delay` allows, or a minute if that's longer.
- It waits as long as a `Retry-After` header asks.
- It records when it may next contact each site, so restarting or crashing
  never makes it poll sooner.

If you'd like it to slow down or stop, please
[open an issue](https://github.com/clmay/steinblick/issues).

## Status

- [x] Reading The Bier Stein's tap list page: tap number, brewery, beer, origin,
      style, ABV, fill percentage, and prices by size
- [x] Fetching that page, with the user agent above
- [x] Saving each check to the database, with a snapshot of the page and its
      taps whenever the taps change
- [x] Reading and following each site's `robots.txt`
- [x] Polling on a schedule
- [x] Polling only around each venue's hours of operation
- [ ] Tap history (on and off tap) and fill-level history
- [ ] An API and apps
- [ ] Other venues
- [ ] A landing page website with CSP

## Development

Tool versions are pinned in `mise.toml`.

    mise install
    mix setup
    mix test

Steinblick only polls when `POLL=true` is set, and never during tests. To poll
the real sites while developing:

    POLL=true iex -S mix phx.server

Don't poll locally while the deployed app is polling. Each copy keeps its own
record of when it may next contact a site, so together they'd poll more often
than the site allows.

Commits follow [Conventional Commits](https://www.conventionalcommits.org/),
checked by [Cocogitto](https://docs.cocogitto.io/). Run `cog install-hook` once
after cloning.

## Releases

Steinblick runs on [Fly.io](https://fly.io/) as a single machine (see
`fly.toml`), with its SQLite database on a volume. Deploys only happen by hand,
so they never interrupt the poller unexpectedly: merging to `main`, pushing a
tag or publishing a release deploys nothing. The
[Deploy workflow](.github/workflows/deploy.yml) deploys a tag when run, using a
Fly deploy token stored as the repository secret `FLY_API_TOKEN`:

    gh workflow run deploy.yml -f tag=v0.2.0

To release, add the new version's section to `CHANGELOG.md` and bump the
version in `mix.exs` in a pull request. Once it's merged, tag `main` with the
version and publish a release for that tag, then deploy the tag when it suits,
outside the poller's checks if you can. Migrations run when the app starts.

Each deploy's image is named after its release, so `fly releases -a steinblick
--image` shows which one is running. To roll back, redeploy an earlier
release's image as it was built, rather than building its tag again:

    fly deploy -a steinblick --image registry.fly.io/steinblick:v0.2.0

## License

Copyright © 2026 Chase May

Steinblick's code is free software under the
[GNU Affero General Public License](LICENSE), version 3 or (at your option) any
later version. If you run a modified version as a network service, the license
asks you to offer its source to that service's users.

The tap lists Steinblick collects belong to the venues that publish them. This
license covers the code only, not that data.
