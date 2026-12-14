#!/usr/bin/env python3
"""List the cheapest OpenRouter models that can call tools, from the live catalog.

Prices and free tiers change weekly, so the skill keeps no price table: run this
before picking a model. Reads only the public catalog; sends no key.

usage: models.py [--free] [--max-price USD_PER_MTOK_INPUT] [--limit N] [--match TEXT]
"""
import argparse
import json
import sys
import urllib.request

CATALOG = "https://openrouter.ai/api/v1/models"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--free", action="store_true", help="only models priced at zero")
    parser.add_argument("--max-price", type=float, default=0.5,
                        help="highest input price in USD per million tokens (default 0.5)")
    parser.add_argument("--limit", type=int, default=20)
    parser.add_argument("--match", default="", help="keep ids containing this text")
    args = parser.parse_args()

    try:
        with urllib.request.urlopen(CATALOG, timeout=20) as response:
            models = json.load(response)["data"]
    except Exception as error:  # network or shape problems: say so, do not guess
        print(f"could not read the OpenRouter catalog: {error}", file=sys.stderr)
        return 1

    rows = []
    for model in models:
        if "tools" not in (model.get("supported_parameters") or []):
            continue  # a subagent that cannot call tools cannot read a file
        if args.match and args.match not in model["id"]:
            continue
        try:
            price_in = float(model["pricing"]["prompt"]) * 1e6
            price_out = float(model["pricing"]["completion"]) * 1e6
        except (KeyError, TypeError, ValueError):
            continue
        if price_in < 0 or price_out < 0:
            continue  # routers with variable pricing
        if args.free and (price_in or price_out):
            continue
        if price_in > args.max_price:
            continue
        rows.append((price_in + price_out, price_in, price_out,
                     model.get("context_length") or 0, model["id"],
                     model.get("expiration_date") or ""))

    rows.sort()
    print(f"{'input':>7} {'output':>7} {'context':>9}  id   (USD per million tokens)")
    for _, price_in, price_out, context, model_id, expires in rows[: args.limit]:
        note = f"  ends {expires}" if expires else ""
        print(f"{price_in:7.2f} {price_out:7.2f} {context:9d}  {model_id}{note}")
    if not rows:
        print("no model matched", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
