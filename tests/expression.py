"""Evaluates the `if` of a job of a workflow for given results and outputs of the jobs it needs.

Covers the part of the expression language the conditions of pipeline.yml and release.yml use:
needs.<job>.result, needs.<job>.outputs.<name>, inputs.<name>, github.<name>, fromJSON(...) with a
property path, contains, startsWith, !cancelled(), ! before a value, ==, !=, &&, || and
parentheses. Prints true or false.

Usage: python3 -I expression.py '<expression>' '<context as JSON>'
       context: {"results": {"<job>": "<result>"}, "outputs": {"<job>": {"<name>": "<value>"}},
                 "inputs": {"<name>": "<value>"}, "github": {"<name>": "<value>"},
                 "cancelled": false}
"""

import json
import re
import sys

expression, context = sys.argv[1], json.loads(sys.argv[2])
results = context.get("results", {})
outputs = context.get("outputs", {})
inputs = context.get("inputs", {})
github = context.get("github", {})
cancelled = context.get("cancelled", False)


def result(job):
    return results.get(job, "skipped")


def output(job, name):
    return outputs.get(job, {}).get(name, "")


def from_json(text, path):
    value = json.loads(text) if text else None
    for key in path:
        value = value.get(key) if isinstance(value, dict) else None
    return value


def contains(haystack, needle):
    return needle in haystack


def starts_with(text, prefix):
    # As in GitHub: case-insensitive, on the string forms of the values.
    return str(text or "").lower().startswith(str(prefix or "").lower())


source = expression.strip()
source = " ".join(re.sub(r"^\$\{\{|\}\}$", "", source).split())
if re.search(r"\b(always|success|failure|format|join|toJSON|endsWith)\(", source):
    sys.exit("unsupported function in: " + source)


source = re.sub(r"fromJSON\('([^']*)'\)", lambda m: "json.loads(%r)" % m.group(1), source)
source = re.sub(r"needs\.([\w-]+)\.result", lambda m: "result(%r)" % m.group(1), source)
source = re.sub(r"needs\.([\w-]+)\.outputs\.([\w-]+)", lambda m: "output(%r, %r)" % (m.group(1), m.group(2)), source)
source = re.sub(r"inputs\.([\w-]+)", lambda m: "inputs.get(%r, '')" % m.group(1), source)
source = re.sub(r"github\.([\w-]+)", lambda m: "github.get(%r, '')" % m.group(1), source)


def json_path(match):
    path = [part for part in match.group(2).split(".") if part]
    return "from_json(%s, %r)" % (match.group(1), path)


# The argument of fromJSON holds at most one level of parentheses, such as output('plan', 'config').
source = re.sub(r"fromJSON\(((?:[^()]|\([^()]*\))*)\)((?:\.[\w-]+)*)", json_path, source)
source = source.replace("startsWith(", "starts_with(")
source = source.replace("!cancelled()", "(not cancelled)")
source = source.replace("&&", " and ").replace("||", " or ")
source = re.sub(r"!(?!=)", " not ", source)

print("true" if eval(source) else "false")
