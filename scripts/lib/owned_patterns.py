"""Count owned-pattern matches per file and compare them with a baseline.

Usage: owned_patterns.py check|current <rules.toml> <baseline.txt>

`current` prints today's `<rule> <path> <count>` lines. `check` compares them
with the baseline and prints one error per difference; it exits 1 when there
is any. Counts are matching lines (rg --count) outside each rule's owners.
"""

import os
import subprocess
import sys
import tomllib


def load_rules(path):
    with open(path, "rb") as f:
        data = tomllib.load(f)
    rules = data.get("rules", {})
    for name, rule in rules.items():
        for key in ("patterns", "paths", "message"):
            if key not in rule:
                raise SystemExit(f"error: rule {name} in {path} has no {key}.")
    return rules


def owner_glob(owner):
    return owner.rstrip("/") + "/**" if os.path.isdir(owner) else owner


def counts_for(rule):
    command = ["rg", "--count", "--no-messages"]
    name_glob = rule.get("files")
    command += ["--glob", f"**/{name_glob}.swift" if name_glob else "*.swift"]
    for owner in rule.get("owners", []):
        command += ["--glob", "!" + owner_glob(owner)]
    for pattern in rule["patterns"]:
        command += ["-e", pattern]
    command += rule["paths"]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode not in (0, 1):
        raise SystemExit(f"error: rg failed with exit {result.returncode}: {result.stderr.strip()}")
    counts = {}
    for line in result.stdout.splitlines():
        path, _, count = line.rpartition(":")
        counts[path] = int(count)
    return counts


def current(rules):
    rows = []
    for name in sorted(rules):
        for path, count in sorted(counts_for(rules[name]).items()):
            rows.append((name, path, count))
    return rows


def load_baseline(path, rules):
    baseline = {}
    errors = []
    with open(path, encoding="utf-8") as f:
        for number, raw in enumerate(f, 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split()
            if len(parts) != 3 or not parts[2].isdigit():
                errors.append(f"{path}:{number}: expected '<rule> <path> <count>'.")
                continue
            rule, file_path, count = parts
            if rule not in rules:
                errors.append(f"{path}:{number}: unknown rule {rule}.")
                continue
            baseline[(rule, file_path)] = int(count)
    return baseline, errors


def check(rules, baseline_path):
    baseline, errors = load_baseline(baseline_path, rules)
    found = {(rule, path): count for rule, path, count in current(rules)}
    for (rule, path), count in sorted(found.items()):
        recorded = baseline.get((rule, path))
        message = rules[rule]["message"]
        if recorded is None:
            errors.append(f"{path} has {count} line(s) matching {rule}. {message}")
        elif count > recorded:
            errors.append(f"{path} has {count} line(s) matching {rule}; the baseline allows {recorded}. {message}")
        elif count < recorded:
            errors.append(f"{path} now has {count} line(s) matching {rule}, fewer than the {recorded} recorded. Lower it in {baseline_path} to {count} in this commit.")
    for (rule, path), recorded in sorted(baseline.items()):
        if (rule, path) not in found:
            errors.append(f"{baseline_path} lists {path} for {rule}, which no longer matches. Remove its line.")
    for error in errors:
        print(f"error: {error}", file=sys.stderr)
    if not errors:
        print(f"ok: {len(rules)} owned-pattern rules, {sum(found.values())} baseline line(s) in {len(found)} file/rule pair(s), none new")
    return 1 if errors else 0


def main(argv):
    if len(argv) != 4 or argv[1] not in ("check", "current"):
        print(__doc__, file=sys.stderr)
        return 2
    rules = load_rules(argv[2])
    if argv[1] == "current":
        for rule, path, count in current(rules):
            print(rule, path, count)
        return 0
    return check(rules, argv[3])


if __name__ == "__main__":
    sys.exit(main(sys.argv))
