#!/usr/bin/env python3
# Builds site/index.html (the promotional page) from site/page.html and the artwork in brand/.
# stickley.svg is the Koha Yellow Sticky mascot, copied from that plugin's brand folder.
import base64, pathlib
here = pathlib.Path(__file__).resolve().parent
brand = here.parent / 'brand'
s = (here / 'page.html').read_text('utf-8')
s = s.replace('%%MASCOT%%', (brand / 'shout-mascot-animated.svg').read_text('utf-8').strip())
s = s.replace('%%ICON64%%', base64.b64encode((brand / 'shout-icon.svg').read_bytes()).decode())
s = s.replace('%%STICKLEY64%%', base64.b64encode((here / 'stickley.svg').read_bytes()).decode())
(here / 'index.html').write_text(s, 'utf-8')
