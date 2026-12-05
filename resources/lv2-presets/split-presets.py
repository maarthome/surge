#!/usr/bin/env python3
"""Move the LV2 presets JUCE wrote into manifest.ttl out to factory_presets.ttl, grouped into
pset:Bank entries taken from the patch categories.

usage: split-presets.py <bundle dir>

JUCE writes one preset per program, labelled "Category/Name" by
SurgeSynthProcessor::getProgramName(). Thousands of them in the manifest get read by every host
that scans the bundle, so they live in their own file and the manifest points at it with a single
rdfs:seeAlso line, which build-lv2-pi.sh adds per device.
"""
import os
import re
import sys

THIRD_PARTY = "3rd party / "
LABEL = re.compile(r'rdfs:label\s+"((?:[^"\\]|\\.)*)"')


def bank_and_title(label):
    """(bank, title) for a "Category/Name" program label. 3rd party banks sort apart."""
    third = label.startswith(THIRD_PARTY)
    head, _, tail = (label[len(THIRD_PARTY):] if third else label).partition("/")
    return ("3P " if third else "") + head, tail or head


def quote(s):
    return s.replace("\\", "\\\\").replace('"', '\\"')


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    bundle = sys.argv[1]
    manifest = os.path.join(bundle, "manifest.ttl")
    with open(manifest, encoding="utf-8") as f:
        text = f.read()

    stanzas = [s.strip() for s in re.split(r"\n\s*\n", text) if s.strip()]
    presets = [s for s in stanzas if "a pset:Preset" in s]
    if not presets:
        print("split-presets: no presets in the manifest, nothing to do")
        return 0

    plugin = re.search(r"<([^>]+)>\s*\n\s*a lv2:Plugin", text)
    if plugin is None:
        sys.exit("split-presets: no lv2:Plugin subject in " + manifest)
    uri = plugin.group(1)

    banked = []
    for stanza in presets:
        label = LABEL.search(stanza)
        if label is None:
            sys.exit("split-presets: a preset stanza has no rdfs:label")
        bank, title = bank_and_title(label.group(1))
        banked.append((stanza, bank, title))

    banks = sorted({bank for _, bank, _ in banked})
    index = {bank: i for i, bank in enumerate(banks)}

    out = [s for s in stanzas if s.startswith("@prefix")]
    for bank in banks:
        out.append('<%s:bank%d>\n\tlv2:appliesTo <%s> ;\n\ta pset:Bank ;\n\trdfs:label "%s" .'
                   % (uri, index[bank], uri, quote(bank)))
    for stanza, bank, title in banked:
        banked_label = 'pset:bank <%s:bank%d> ;\n\trdfs:label "%s"' % (uri, index[bank], quote(title))
        out.append(LABEL.sub(lambda _m: banked_label, stanza, count=1))

    with open(os.path.join(bundle, "factory_presets.ttl"), "w", encoding="utf-8") as f:
        f.write("\n\n".join(out) + "\n")
    with open(manifest, "w", encoding="utf-8") as f:
        f.write("\n\n".join(s for s in stanzas if s not in presets) + "\n")

    print("split-presets: %d presets in %d banks -> factory_presets.ttl" % (len(banked), len(banks)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
