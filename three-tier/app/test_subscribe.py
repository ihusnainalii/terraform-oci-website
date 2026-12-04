"""Run: python3 three-tier/app/test_subscribe.py"""
import os
import sys

sys.path.insert(0, os.path.dirname(__file__))
from subscribe import normalize  # noqa: E402

good = {
    "name@example.com": "name@example.com",
    "  First.Last+tag@Sub.Example.co.uk ": "first.last+tag@sub.example.co.uk",
    "a_b-c@my-domain.io": "a_b-c@my-domain.io",
}
bad = ["", "   ", "plain", "@example.com", "name@", "name@example", "name@.com", "name@example..com",
       ".name@example.com", "name.@example.com", "na..me@example.com", "name@-example.com",
       "name@example-.com", "name@exa mple.com", "name@example.c", "a" * 65 + "@example.com",
       "x@" + "a" * 250 + ".com", None, 42, ["a@b.co"], "name@example.com\n<script>"]

for raw, want in good.items():
    assert normalize(raw) == want, (raw, normalize(raw))
for raw in bad:
    assert normalize(raw) is None, raw
print(f"ok: {len(good)} valid, {len(bad)} rejected")
