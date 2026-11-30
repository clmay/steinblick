# Steinblick

Steinblick keeps a history of what's on tap at bars and bottle shops. It reads
each venue's public tap list, saves what it finds, and records when beers go on
and off tap and how full their kegs are.

The first venue is [The Bier Stein](https://thebierstein.com/) in Eugene, Oregon.

## For site operators

Steinblick identifies itself with this user agent:

    steinblick/<version> (+https://github.com/clmay/steinblick)

Steinblick follows every site's `robots.txt`: it skips pages a site disallows
and never fetches more often than the site's `Crawl-delay` allows. Right now it
only fetches when someone runs it by hand, and it won't fetch on a schedule
until reading `robots.txt` is built. If you'd like it to slow down or stop,
please [open an issue](https://github.com/clmay/steinblick/issues).

## Status

- [x] Reading The Bier Stein's tap list page: tap number, brewery, beer, origin,
  style, ABV, fill percentage, and prices by size
- [x] Fetching that page, with the user agent above
- [x] Saving each check to the database, with a snapshot of the page and its
  taps whenever the taps change
- [ ] Reading and following each site's `robots.txt`
- [ ] Polling on a schedule
- [ ] Tap history (on and off tap) and fill-level history
- [ ] An API and apps
- [ ] Other venues
- [ ] A landing page website with CSP

## Development

Tool versions are pinned in `mise.toml`.

    mise install
    mix setup
    mix test

Commits follow [Conventional Commits](https://www.conventionalcommits.org/),
checked by [Cocogitto](https://docs.cocogitto.io/). Run `cog install-hook` once
after cloning.

## License

Copyright © 2026 Chase May

Steinblick's code is free software under the
[GNU Affero General Public License](LICENSE), version 3 or (at your option) any
later version. If you run a modified version as a network service, the license
asks you to offer its source to that service's users.

The tap lists Steinblick collects belong to the venues that publish them. This
license covers the code only, not that data.
