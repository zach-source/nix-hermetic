import sys


def xml_escape(value):
    return (
        value.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace('"', "&quot;")
    )


name, rc, log_path, out_path = sys.argv[1:5]
with open(log_path, "r", encoding="utf-8", errors="replace") as handle:
    log = handle.read().replace("]]>", "]]&gt;")

failed = rc != "0"
failure = ""
if failed:
    failure = f'<failure message="exit {xml_escape(rc)}"><![CDATA[{log}]]></failure>'

xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<testsuite name="{xml_escape(name)}" tests="1" failures="{1 if failed else 0}" errors="0">
  <testcase name="{xml_escape(name)}" classname="nix-hermetic">{failure}</testcase>
</testsuite>
"""
with open(out_path, "w", encoding="utf-8") as handle:
    handle.write(xml)
