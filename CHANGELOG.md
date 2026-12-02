## v0.2.0 - 2026-12-02

#### Features

- (**poller**) log changed values as old → new - (a49dff4) - Chase May
- (**poller**) follow the tap list's redirects, reading another site's robots.txt first - (c3c6f43) - Chase May
- (**robots**) parse no more than 500 KiB of robots.txt - (dda8fef) - Chase May
- (**schedule**) give each check's time, and the part of the venue's day - (dec8555) - Chase May

#### Bug Fixes

- (**http**) count any 2xx response as a success - (0461767) - Chase May
- (**http**) follow redirects only for robots.txt, up to five as RFC 9309 says - (bed64e4) - Chase May
- (**poller**) wait for the next margin when the venue will be closed by the next poll - (ce01c87) - Chase May
- (**robots**) match URLs against robots.txt as RFC 9309 says - (cc40ee9) - Chase May
- (**robots**) wait on a robots.txt that answers 429, instead of taking it as no file - (43291b0) - Chase May

#### Documentation

- (**changelog**) add the changelog for v0.1.0 - (6be93d7) - Chase May

#### Build system

- (**cog**) tag versions with a v prefix - (533a865) - Chase May
- (**deps**) bump daisyui from v5.5.20 to v5.8.3 - (9b73a2f) - dependabot[bot]
- (**deps**) bump phoenix_live_dashboard from 0.8.7 to 0.9.1 - (03707fc) - dependabot[bot]
- (**deps**) bump dns_cluster from 0.2.0 to 0.3.1 - (09c7142) - dependabot[bot]

#### Continuous Integration

- (**deploy**) name each image after its release, with OCI labels - (6370f83) - Chase May
- (**deploy**) deploy only when run by hand - (ddab791) - Chase May
- (**deploy**) deploy to Fly.io when a release is published, or a tag on request - (ac688e9) - Chase May

#### Refactoring

- (**poller**) check at scheduled times, and count the rate limit from each request's start - (0475c8a) - Chase May

#### Style

- (**readme**) line up wrapped task list items - (840ff91) - Chase May

---

## v0.1.0 - 2026-12-01

#### Features

- (**bier-stein**) read hours of operation from the page - (6fbb4d4) - Chase May
- (**bier-stein**) expose the tap page's public URL - (8e6e9b2) - Chase May
- (**bier-stein**) identify with a user agent - (3c14398) - Chase May
- (**bier-stein**) return non-200 status as an error - (29ad3b0) - Chase May
- (**bier-stein**) fetch the tap page - (9868dc9) - Chase May
- (**bier-stein**) parse prices - (5170f48) - Chase May
- (**bier-stein**) parse fill percent - (fa2f04b) - Chase May
- (**bier-stein**) parse ABV - (69ac49c) - Chase May
- (**bier-stein**) parse description - (ea6919a) - Chase May
- (**bier-stein**) parse brewery, beer and origin - (b43861f) - Chase May
- (**bier-stein**) parse tap numbers - (174816b) - Chase May
- (**hours**) remember each source's latest hours of operation - (4c9eb94) - Chase May
- (**http**) label requests from development in the user agent - (1d76e1b) - Chase May
- (**http**) report Retry-After with error statuses - (195cc25) - Chase May
- (**poller**) log when the venue opens, is open, and has closed - (8a88570) - Chase May
- (**poller**) log hours of operation when they change - (504fea6) - Chase May
- (**poller**) log each tap that changed - (7f7dd2f) - Chase May
- (**poller**) log each request, and the next poll once its wait is set - (1d65c58) - Chase May
- (**poller**) refuse sources whose hours are on a separate page - (171d91d) - Chase May
- (**poller**) learn hours of operation daily from the tap list page - (c7d2ffd) - Chase May
- (**poller**) follow each venue's hours of operation - (87e37e6) - Chase May
- (**poller**) log each poll - (e165296) - Chase May
- (**poller**) start polling when POLL is set - (81d355e) - Chase May
- (**poller**) claim the site's request slot before polling - (50b6d10) - Chase May
- (**poller**) supervise a poller per source - (2bdb534) - Chase May
- (**poller**) poll a source on a schedule - (fa80abc) - Chase May
- (**poller**) poll a source once - (50386f9) - Chase May
- (**poller**) compute the delay between polls - (fce8373) - Chase May
- (**rate-limit**) timestamp request slots - (c27fc48) - Chase May
- (**rate-limit**) remember each site's delay - (c5fdae2) - Chase May
- (**rate-limit**) push a site's next slot back - (0ff299a) - Chase May
- (**rate-limit**) claim a site's next request slot - (f33c5df) - Chase May
- (**robots**) fetch a site's robots.txt - (e03dc3e) - Chase May
- (**schedule**) distinguish hours of operation, and one hour on either side, from hours closed - (78ce54e) - Chase May
- (**snapshots**) record each poll - (d01b4a4) - Chase May
- (**snapshots**) add snapshots and checks tables - (917b74a) - Chase May
- (**sources**) define a behaviour for sources - (89adbb8) - Chase May

#### Bug Fixes

- (**bier-stein**) fetch once and return network errors - (0a4e745) - Chase May
- (**poller**) wait the crawl delay between robots.txt and the tap list - (baf7751) - Chase May
- (**schedule**) start the margin at closing time, and end polling on its last mark - (5f9a251) - Chase May
- (**schedule**) poll the margins on their 10-minute marks - (3c49336) - Chase May

#### Documentation

- (**license**) license the code under AGPL-3.0-or-later - (00b5d5f) - Chase May
- (**readme**) describe the crawl delay and margin marks as built - (91b9acc) - Chase May
- (**readme**) describe polling around hours of operation - (c82099a) - Chase May
- (**readme**) describe polling and how it follows robots.txt - (c2077f7) - Chase May
- track status as a checklist - (9f11181) - Chase May
- document modules and public functions - (6a106e7) - Chase May
- write README - (7799663) - Chase May

#### Tests

- (**bier-stein**) check the shape of every parsed tap - (cb801b1) - Chase May
- (**bier-stein**) express tap numbers as a range - (f86d5f8) - Chase May

#### Build system

- (**deps**) add tz - (11cf451) - Chase May
- (**deps**) add robots_txt - (28bd635) - Chase May
- (**deps**) add credo, sobelow and mix_audit - (8e7ff31) - Chase May
- (**fly**) deploy to Fly.io - (f8880d5) - Chase May
- (**mise**) pin flyctl - (74da7fa) - Chase May
- (**precommit**) run credo and sobelow - (af29047) - Chase May
- (**release**) add a release and Dockerfile - (45a3cf9) - Chase May
- pin tools with mise and enforce conventional commits - (ebccf6f) - Chase May

#### Continuous Integration

- (**actions**) run checks on pull requests, main and weekly - (59a6c0c) - Chase May
- (**dependabot**) update deps and actions weekly - (af68203) - Chase May

#### Refactoring

- (**credo**) clear findings in generated code - (f9fe06f) - Chase May
- (**http**) fetch pages through one shared client - (76cd41a) - Chase May
- (**snapshots**) refer to the check type in specs - (fad7fec) - Chase May
- (**sources**) rename url to taplist_url - (f348353) - Chase May

#### Miscellaneous Chores

- (**web**) defer the content security policy until the website exists - (7fbbac2) - Chase May
- generate Phoenix app - (52b2c80) - Chase May
