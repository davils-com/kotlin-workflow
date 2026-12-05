"""Keeps the trust rule for local builds of Kreate out of CI.

A developer's machine trusts unsigned com.davils builds with the version X.Y.Z-local-SNAPSHOT,
which kreateLocalPublish installs there, through one rule in gradle/verification-metadata.xml. In
CI no such build exists, and a remote that served one on a path Kreate cannot exclude would be
trusted without a signature.

    strip    removes the rule by its exact text from every gradle/verification-metadata.xml of a
             checkout, keeps a copy of each file it changed, and then reads every file the way
             Gradle does: it fails when a <trust> entry still admits a local build, when a file is
             not UTF-8, declares a DOCTYPE or cannot be read, and when gradle.properties switches
             dependency verification off.
    restore  puts back the files strip changed, for the one job that rewrites them.

Run with python -I. Exit status 0 when everything holds, 1 when something does not, 2 on misuse.
"""

import argparse
import hashlib
import json
import os
import re
import sys
import xml.parsers.expat

# Exactly the text Kreate writes into <trusted-artifacts>, TRUST_RULE_XML of kreate-settings.
RULE = (
    '<trust group="^com[.]davils($|([.].*))" version=".*-local-SNAPSHOT" regex="true" '
    'reason="Builds installed by kreateLocalPublish are unsigned and exist on this machine only. '
    'Every other com.davils artifact is verified by its signature."/>'
)
RULE_BYTES = RULE.encode("utf-8")

# Every local build lives in this group or below it.
LOCAL_GROUP = "com.davils"
# Every local version ends like this; a local file name carries "-local-" through its version.
LOCAL_VERSION_SUFFIX = "-local-snapshot"
LOCAL_MARKER = "-local-"
# Files only an IDE fetches. Trusting them does not let anything into a build.
IDE_ONLY_SUFFIXES = ("-javadoc.jar", "-sources.jar")

# Coordinates of a local build. An entry that matches all of them is refused whatever else holds.
SAMPLE_GROUPS = ("com.davils", "com.davils.kreate", "com.davils.x")
SAMPLE_NAME = "lib"
SAMPLE_VERSION = "1.0.0-local-SNAPSHOT"
SAMPLE_FILES = tuple("lib-1.0.0-local-SNAPSHOT." + extension for extension in ("jar", "module", "pom", "klib"))

PRUNED_DIRECTORIES = {".git", ".gradle", "node_modules"}
METADATA_NAME = "verification-metadata.xml"
VERIFICATION_PROPERTY = "org.gradle.dependency.verification"


class Refused(Exception):
    """A file that cannot be accepted."""


class Unknown(Exception):
    """A regular expression outside the part of Java's syntax this script reads like Java does."""


# ---------------------------------------------------------------------------------------------
# Regular expressions
#
# Gradle matches a pattern of a <trust> entry with String.matches, so a pattern has to match the
# whole value, with Java's syntax. This script does not run Java's engine. It reads a small part
# of the syntax, where Java and Python agree, and proves from it that a pattern cannot match any
# local coordinate. Whatever lies outside that part proves nothing, so an entry that relies on it
# is refused.
# ---------------------------------------------------------------------------------------------

PUNCTUATION = set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")
CLASS_SHORTHANDS = set("dDwWsS")
GROUP_OPENERS = ("(?<=", "(?<!", "(?:", "(?=", "(?!")
QUANTIFIER_BOUNDS = re.compile(r"\{[0-9]+(,[0-9]*)?\}")


def tokens(pattern):
    """Splits a pattern into (kind, value) tokens, or raises Unknown.

    Kinds: lit (one literal character), other (one character of a set), any (.), start (^),
    end ($), open (an opening group, value is its opener), close, alt (|), quant (a quantifier).
    """
    out = []
    depth = 0
    index = 0
    while index < len(pattern):
        char = pattern[index]
        if char == "\\":
            following = pattern[index + 1:index + 2]
            if following in PUNCTUATION and following:
                out.append(("lit", following))
            elif following and following in CLASS_SHORTHANDS:
                out.append(("other", None))
            else:
                # \Q, \p{..}, \x.., \u...., \0.., \b, \A, \z, \Z, \G, \h, \R, back references and
                # whatever else either dialect reads differently or not at all.
                raise Unknown("the escape \\" + following)
            index += 2
        elif char == "[":
            index = read_class(pattern, index, out)
        elif char == "(":
            if pattern.startswith("(?", index):
                opener = next((candidate for candidate in GROUP_OPENERS if pattern.startswith(candidate, index)), None)
                if opener is None:
                    raise Unknown("the group " + pattern[index:index + 4] + "...")
            else:
                opener = "("
            out.append(("open", opener))
            depth += 1
            index += len(opener)
        elif char == ")":
            depth -= 1
            if depth < 0:
                raise Unknown("an unbalanced )")
            out.append(("close", None))
            index += 1
        elif char == "|":
            out.append(("alt", None))
            index += 1
        elif char in "*+?":
            if not out or out[-1][0] in ("open", "alt", "quant", "start"):
                raise Unknown("a dangling quantifier")
            out.append(("quant", char))
            index += 1
            if pattern[index:index + 1] in ("?", "+") and pattern[index:index + 1]:
                index += 1
        elif char == "{":
            bounds = QUANTIFIER_BOUNDS.match(pattern, index)
            if bounds is None or not out or out[-1][0] in ("open", "alt", "quant", "start"):
                raise Unknown("a { that is no quantifier")
            out.append(("quant", bounds.group(0)))
            index = bounds.end()
            if pattern[index:index + 1] in ("?", "+") and pattern[index:index + 1]:
                index += 1
        elif char == ".":
            out.append(("any", None))
            index += 1
        elif char == "^":
            out.append(("start", None))
            index += 1
        elif char == "$":
            out.append(("end", None))
            index += 1
        else:
            out.append(("lit", char))
            index += 1
    if depth != 0:
        raise Unknown("an unclosed group")
    return out


def read_class(pattern, index, out):
    """Reads a character class starting at index. Only flat classes: Java nests [..] and knows
    && inside a class, Python does neither."""
    position = index + 1
    negated = pattern[position:position + 1] == "^"
    if negated:
        position += 1
    if pattern[position:position + 1] == "]":
        raise Unknown("a class that starts with ]")
    members = []
    while position < len(pattern) and pattern[position] != "]":
        char = pattern[position]
        if char == "[":
            raise Unknown("a nested class")
        if char == "&" and pattern[position + 1:position + 2] == "&":
            raise Unknown("a class intersection")
        if char == "\\":
            following = pattern[position + 1:position + 2]
            if following and following in PUNCTUATION:
                members.append(following)
            elif following and following in CLASS_SHORTHANDS:
                members.append(None)
            else:
                raise Unknown("the escape \\" + following + " in a class")
            position += 2
            continue
        members.append(char)
        position += 1
    if position >= len(pattern):
        raise Unknown("an unclosed class")
    if not negated and len(members) == 1 and members[0] is not None and members[0] != "-":
        out.append(("lit", members[0]))
    else:
        out.append(("other", None))
    return position + 1


def top_level_alternation(toks):
    depth = 0
    for kind, _ in toks:
        if kind == "open":
            depth += 1
        elif kind == "close":
            depth -= 1
        elif kind == "alt" and depth == 0:
            return True
    return False


def literal_of(toks):
    """The one string a pattern matches when it is nothing but literal characters, else None."""
    body = list(toks)
    if body and body[0][0] == "start":
        body = body[1:]
    if body and body[-1][0] == "end":
        body = body[:-1]
    if all(kind == "lit" for kind, _ in body):
        return "".join(value for _, value in body)
    return None


def mandatory_prefix(toks):
    """A string every match starts with, or None when the pattern has a top-level alternative."""
    if top_level_alternation(toks):
        return None
    body = toks[1:] if toks and toks[0][0] == "start" else toks
    prefix = []
    stop = len(body)
    for position, (kind, value) in enumerate(body):
        if kind != "lit":
            stop = position
            break
        prefix.append(value)
    if stop < len(body) and body[stop][0] == "quant" and prefix:
        prefix.pop()
    return "".join(prefix)


def mandatory_suffix(toks):
    """A string every match ends with, or None when the pattern has a top-level alternative."""
    if top_level_alternation(toks):
        return None
    body = toks[:-1] if toks and toks[-1][0] == "end" else toks
    suffix = []
    for kind, value in reversed(body):
        if kind != "lit":
            break
        suffix.append(value)
    return "".join(reversed(suffix))


def leading_negative_lookahead(toks):
    """The literal inside a (?!...) the pattern starts with, or None."""
    body = toks[1:] if toks and toks[0][0] == "start" else toks
    if not body or body[0] != ("open", "(?!"):
        return None
    depth = 0
    for position, (kind, _) in enumerate(body):
        if kind == "open":
            depth += 1
        elif kind == "close":
            depth -= 1
            if depth == 0:
                inner = body[1:position]
                if top_level_alternation(inner):
                    return None
                return literal_of(inner)
    return None


# ---------------------------------------------------------------------------------------------
# Whether one attribute of a <trust> entry keeps every local build out
# ---------------------------------------------------------------------------------------------

def group_excludes(value, regex):
    if not regex:
        return value != LOCAL_GROUP and not value.startswith(LOCAL_GROUP + ".")
    toks = tokens(value)
    literal = literal_of(toks)
    if literal is not None:
        return group_excludes(literal, False)
    excluded = leading_negative_lookahead(toks)
    if excluded and LOCAL_GROUP.startswith(excluded):
        return True
    prefix = mandatory_prefix(toks)
    if prefix is None:
        return False
    shared = min(len(prefix), len(LOCAL_GROUP))
    if prefix[:shared] != LOCAL_GROUP[:shared]:
        return True
    return len(prefix) > len(LOCAL_GROUP) and prefix[len(LOCAL_GROUP)] != "."


def version_excludes(value, regex):
    if not regex:
        return LOCAL_MARKER not in value.lower()
    toks = tokens(value)
    literal = literal_of(toks)
    if literal is not None:
        return version_excludes(literal, False)
    suffix = mandatory_suffix(toks)
    if not suffix:
        return False
    suffix = suffix.lower()
    return not (LOCAL_VERSION_SUFFIX.endswith(suffix) or suffix.endswith(LOCAL_VERSION_SUFFIX))


def file_excludes(value, regex):
    if not regex:
        return value.endswith(IDE_ONLY_SUFFIXES) or LOCAL_MARKER not in value.lower()
    toks = tokens(value)
    literal = literal_of(toks)
    if literal is not None:
        return file_excludes(literal, False)
    suffix = mandatory_suffix(toks)
    return bool(suffix) and suffix.endswith(IDE_ONLY_SUFFIXES)


PROOFS = (("group", group_excludes), ("version", version_excludes), ("file", file_excludes))


def regex_readings(attributes):
    """How Gradle reads the regex attribute: Boolean.parseBoolean, so "true" in any letter case.
    A value outside ASCII is read both ways rather than guessed."""
    value = attributes.get("regex")
    if value is None:
        return (False,)
    if value.isascii():
        return (value.lower() == "true",)
    return (True, False)


def matches_a_sample(attributes, regex):
    """Whether Python, reading the patterns as written, matches a local coordinate. Only a
    second line of defence: a pattern Python cannot compile proves nothing here either."""
    def matches(name, candidates):
        if name not in attributes:
            return True
        pattern = attributes[name]
        if not regex:
            return pattern in candidates
        try:
            compiled = re.compile(pattern)
        except (re.error, RecursionError):
            return True
        return any(compiled.fullmatch(candidate) for candidate in candidates)

    return (matches("group", SAMPLE_GROUPS) and matches("name", (SAMPLE_NAME,))
            and matches("version", (SAMPLE_VERSION,)) and matches("file", SAMPLE_FILES))


def admits_a_local_build(attributes):
    """None when the entry keeps every local build out, otherwise why it does not."""
    for regex in regex_readings(attributes):
        excluded_by = None
        for name, proof in PROOFS:
            if name not in attributes:
                continue
            try:
                if proof(attributes[name], regex):
                    excluded_by = name
                    break
            except Unknown:
                continue
        if excluded_by is not None and not matches_a_sample(attributes, regex):
            continue
        if excluded_by is not None:
            return "it matches the local build " + LOCAL_GROUP + ":" + SAMPLE_NAME + ":" + SAMPLE_VERSION
        named = [name for name, _ in PROOFS if name in attributes]
        if not named:
            return "it names no group, version or file, so it trusts every artifact"
        return ("none of its " + "/".join(named) + " attributes provably excludes a com.davils "
                "artifact with a -local-SNAPSHOT version")
    return None


# ---------------------------------------------------------------------------------------------
# Files
# ---------------------------------------------------------------------------------------------

BYTE_ORDER_MARKS = (
    (b"\x00\x00\xfe\xff", "UTF-32"),
    (b"\xff\xfe\x00\x00", "UTF-32"),
    (b"\xfe\xff", "UTF-16"),
    (b"\xff\xfe", "UTF-16"),
)
DECLARED_ENCODING = re.compile(r"""\A﻿?<\?xml\s[^>]*?\bencoding\s*=\s*(["'])(.*?)\1""")


def require_utf8(data):
    for mark, name in BYTE_ORDER_MARKS:
        if data.startswith(mark):
            raise Refused("it starts with a " + name + " byte order mark; only UTF-8 is read")
    if b"\x00" in data:
        raise Refused("it contains a NUL byte; only UTF-8 is read")
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as error:
        raise Refused("it is not UTF-8: " + error.reason + " at byte " + str(error.start))
    declared = DECLARED_ENCODING.match(text)
    if declared and declared.group(2).lower() != "utf-8":
        raise Refused("it declares the encoding " + declared.group(2) + "; only UTF-8 is read")


def strip_rule(data):
    """The file without the rule, and how often it was there. A line left with nothing but white
    space by the removal goes, together with its line break."""
    kept = []
    removed = 0
    for line in data.splitlines(keepends=True):
        count = line.count(RULE_BYTES)
        if count:
            removed += count
            line = line.replace(RULE_BYTES, b"")
            if not line.strip(b" \t\r\n\f\v"):
                continue
        kept.append(line)
    return b"".join(kept), removed


def trust_entries(data):
    """Every <trust> element as (line, attributes), read like Gradle's reader does: SAX without
    namespaces, so only an element named exactly trust counts, and no DOCTYPE."""
    parser = xml.parsers.expat.ParserCreate()
    entries = []

    def refuse_doctype(*_):
        raise Refused("it declares a DOCTYPE, which Gradle refuses")

    def start(name, attributes):
        if name == "trust":
            entries.append((parser.CurrentLineNumber, attributes))

    parser.StartDoctypeDeclHandler = refuse_doctype
    parser.StartElementHandler = start
    try:
        parser.Parse(data, True)
    except xml.parsers.expat.ExpatError as error:
        raise Refused("it is no well-formed XML: " + str(error))
    return entries


def describe(attributes):
    return "<trust " + " ".join(name + '="' + value + '"' for name, value in attributes.items()) + "/>"


LINE_BREAK = re.compile(r"\r\n|\r|\n")
UNICODE_ESCAPE = re.compile(r"[0-9A-Fa-f]{4}")


def unescape_properties(text):
    out = []
    index = 0
    while index < len(text):
        char = text[index]
        if char != "\\":
            out.append(char)
            index += 1
            continue
        following = text[index + 1:index + 2]
        if following == "u":
            digits = text[index + 2:index + 6]
            if not UNICODE_ESCAPE.fullmatch(digits):
                raise Refused("it has a malformed \\u escape, which Java refuses")
            out.append(chr(int(digits, 16)))
            index += 6
            continue
        out.append({"t": "\t", "n": "\n", "r": "\r", "f": "\f"}.get(following, following))
        index += 2
    return "".join(out)


def java_properties(text):
    """The entries of a properties file as java.util.Properties.load reads it."""
    lines = LINE_BREAK.split(text)
    entries = {}
    index = 0
    while index < len(lines):
        line = lines[index].lstrip(" \t\f")
        index += 1
        if not line or line[0] in "#!":
            continue
        # An odd number of backslashes at the end continues the line on the next one.
        while (len(line) - len(line.rstrip("\\"))) % 2 == 1:
            line = line[:-1]
            if index >= len(lines):
                break
            line += lines[index].lstrip(" \t\f")
            index += 1
        position = 0
        while position < len(line):
            char = line[position]
            if char == "\\":
                position += 2
                continue
            if char in "=: \t\f":
                break
            position += 1
        key = line[:position]
        rest = line[position:].lstrip(" \t\f")
        if rest[:1] in ("=", ":"):
            rest = rest[1:].lstrip(" \t\f")
        entries[unescape_properties(key)] = unescape_properties(rest)
    return entries


def check_properties(path):
    with open(path, "rb") as handle:
        data = handle.read()
    try:
        text = data.decode("latin-1")
        value = java_properties(text).get(VERIFICATION_PROPERTY)
    except Refused as refused:
        return [path + ": " + str(refused)]
    if value is not None and value.strip().lower() != "strict":
        return [path + ": " + VERIFICATION_PROPERTY + "=" + value + " switches dependency verification off "
                "or to lenient; CI verifies strictly"]
    return []


def candidates(root, extras):
    found = []
    for directory, subdirectories, files in os.walk(root):
        subdirectories[:] = sorted(name for name in subdirectories if name.lower() not in PRUNED_DIRECTORIES)
        if os.path.basename(directory).lower() != "gradle":
            continue
        found.extend(os.path.join(directory, name) for name in sorted(files) if name.lower() == METADATA_NAME)
    found.extend(path for path in extras if os.path.isfile(path))
    unique = []
    seen = set()
    for path in found:
        key = os.path.normcase(os.path.realpath(path))
        if key not in seen:
            seen.add(key)
            unique.append(path)
    return unique


def digest(data):
    return hashlib.sha256(data).hexdigest()


def manifest_file(directory):
    return os.path.join(directory, "manifest.json")


def load_manifest(directory):
    path = manifest_file(directory)
    if not os.path.isfile(path):
        return []
    with open(path, "r", encoding="utf-8") as handle:
        return json.load(handle)


def record(directory, path, original, stripped):
    os.makedirs(directory, exist_ok=True)
    entries = load_manifest(directory)
    copy = os.path.join(directory, str(len(entries)) + ".original")
    with open(copy, "wb") as handle:
        handle.write(original)
    entries.append({"path": os.path.abspath(path), "original": copy, "stripped": digest(stripped)})
    with open(manifest_file(directory), "w", encoding="utf-8") as handle:
        json.dump(entries, handle)


def write_in_place(path, data):
    # Through the existing file, so that its mode and any link to it stay.
    with open(path, "r+b") as handle:
        handle.write(data)
        handle.truncate()


def strip(arguments):
    files = candidates(arguments.root, arguments.candidate)
    problems = []
    if not files:
        print("No gradle/verification-metadata.xml in the checkout, so there is no trust rule to remove.")
    for path in files:
        with open(path, "rb") as handle:
            original = handle.read()
        try:
            require_utf8(original)
        except Refused as refused:
            problems.append(path + ": " + str(refused))
            continue
        stripped, removed = strip_rule(original)
        if removed:
            record(arguments.manifest, path, original, stripped)
            write_in_place(path, stripped)
            print("Removed the trust rule for local builds " + str(removed) + " time(s) from " + path + ".")
        else:
            print(path + " carries no trust rule for local builds.")
        try:
            entries = trust_entries(stripped)
        except Refused as refused:
            problems.append(path + ": " + str(refused))
            continue
        for line, attributes in entries:
            reason = admits_a_local_build(attributes)
            if reason is not None:
                problems.append(path + ":" + str(line) + ": " + describe(attributes) + " admits a local build: " + reason)
    roots = [os.path.dirname(os.path.dirname(path)) for path in files] + list(arguments.build_root)
    seen = set()
    for root in roots:
        properties = os.path.join(root, "gradle.properties")
        key = os.path.normcase(os.path.realpath(properties))
        if key in seen or not os.path.isfile(properties):
            continue
        seen.add(key)
        problems.extend(check_properties(properties))
    for problem in problems:
        print("::error::" + problem.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A"))
    if problems:
        print("CI trusts no local build. Copy the trust rule verbatim from the local development setup of "
              "Kreate, narrow or remove the entries above, and keep dependency verification strict.")
        return 1
    return 0


def restore(arguments):
    rewritten = {os.path.normcase(os.path.realpath(path)) for path in arguments.rewritten}
    problems = []
    for entry in load_manifest(arguments.manifest):
        path = entry["path"]
        if not os.path.isfile(path):
            problems.append(path + " is gone since the trust rule was removed from it")
            continue
        with open(entry["original"], "rb") as handle:
            original = handle.read()
        with open(path, "rb") as handle:
            current = handle.read()
        if current == original:
            continue
        if digest(current) == entry["stripped"] or os.path.normcase(os.path.realpath(path)) in rewritten:
            write_in_place(path, original)
            print("Restored the committed " + path + ".")
        else:
            problems.append(path + " changed after the trust rule was removed from it. Putting the committed "
                            "file back would lose that change, keeping it would delete the rule from the repository.")
    for problem in problems:
        print("::error::" + problem.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A"))
    return 1 if problems else 0


def main(argv):
    parser = argparse.ArgumentParser(prog="local_trust.py")
    commands = parser.add_subparsers(dest="command", required=True)
    strip_command = commands.add_parser("strip")
    strip_command.add_argument("--root", required=True)
    strip_command.add_argument("--manifest", required=True)
    strip_command.add_argument("--candidate", action="append", default=[])
    strip_command.add_argument("--build-root", action="append", default=[])
    restore_command = commands.add_parser("restore")
    restore_command.add_argument("--manifest", required=True)
    restore_command.add_argument("--rewritten", action="append", default=[])
    arguments = parser.parse_args(argv)
    if arguments.command == "strip":
        return strip(arguments)
    return restore(arguments)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
