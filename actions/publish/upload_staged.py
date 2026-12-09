"""Uploads a staged release to a Maven repository, file by file, and resumes one that broke off.

A release repository refuses to overwrite a file. An upload that broke off, such as on a
connection that was reset in the middle of a klib, leaves what it wrote behind, and a direct upload
through Gradle cannot be run again. Here every file is looked up first:

  missing                      -> uploaded, tried again on a network error, a 5xx or a 429, and
                                  read back to be sure the repository serves what was sent
  present and the same         -> skipped, which resumes the release
  present and a signature      -> kept when it is a valid signature of the staged file by the
                                  signing key, because a signature differs on every run
  present and different        -> the release stops: the version cannot be released any more

The files of every publication go up first, the POM of a publication after its other files. The
maven-metadata.xml of the publications comes last, the publications whose artifact names the start
of another one, such as the root of a multiplatform library, after the others: only a listed version
counts as released, so a consumer and the preflight see the version only once every file exists.
The metadata in the repository is merged with the new version, never replaced.

Environment:
  KW_STAGING_DIRECTORY   the Maven repository Gradle published into
  KW_PUBLICATIONS        JSON [{path, artifact, task}], in the order to upload
  KW_REPOSITORY_URL      the release repository
  KW_VERSION             the released version
  KW_RETRIES             how often one request is tried again (default 4)
  KW_BACKOFF_SECONDS     the wait before the first retry, doubled for each further one (default 5)
  KW_REQUEST_TIMEOUT     seconds one request may take (default 600)
  KW_MAVEN_USERNAME, KW_MAVEN_PASSWORD   the repository token
  KW_SIGNING_KEY, KW_SIGNING_PASSWORD    the signing key, to check a signature an earlier run left
  GITHUB_STEP_SUMMARY    receives a table of what happened to each file
"""

import base64
import datetime
import hashlib
import http.client
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ElementTree

CHECKSUMS = (("md5", hashlib.md5), ("sha1", hashlib.sha1), ("sha256", hashlib.sha256), ("sha512", hashlib.sha512))
SIDECARS = (".asc",) + tuple("." + name for name, _ in CHECKSUMS)
METADATA = "maven-metadata.xml"


class Transient(Exception):
    """A request that broke off before the repository answered."""


class Stop(Exception):
    """Ends the upload with an error message."""


def environment(name, default=None):
    value = os.environ.get(name, "")
    if value == "":
        if default is None:
            raise Stop("%s is not set." % name)
        return default
    return value


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def is_checksum(path):
    return any(path.endswith("." + name) for name, _ in CHECKSUMS)


def checksum_value(data):
    """The digest a checksum file holds, whatever whitespace or file name follows it."""
    words = data.decode("ascii", "replace").split()
    return words[0].lower() if words else ""


def is_retryable(status):
    return status is None or status in (408, 425, 429) or 500 <= status <= 599


class Repository:
    def __init__(self, url, username, password, retries, backoff, timeout):
        self.url = url.rstrip("/")
        token = base64.b64encode(("%s:%s" % (username, password)).encode("utf-8")).decode("ascii")
        self.authorization = "Basic " + token
        self.retries = retries
        self.backoff = backoff
        self.timeout = timeout

    def _send(self, method, path, data=None):
        request = urllib.request.Request(self.url + "/" + path, data=data, method=method)
        request.add_header("Authorization", self.authorization)
        if data is not None:
            request.add_header("Content-Type", "application/octet-stream")
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                return response.status, response.read()
        except urllib.error.HTTPError as error:
            return error.code, b""
        except (urllib.error.URLError, http.client.HTTPException, ConnectionError, socket.timeout, OSError) as error:
            raise Transient("%s %s: %s" % (method, path, getattr(error, "reason", error)))

    def _wait(self, attempt):
        time.sleep(self.backoff * (2 ** attempt))

    def get(self, path):
        """Returns (status, body); tried again while the repository cannot answer."""
        attempt = 0
        while True:
            try:
                status, body = self._send("GET", path)
            except Transient as error:
                status, body, reason = None, b"", str(error)
            else:
                reason = "HTTP %d" % status
            if not is_retryable(status):
                return status, body
            if attempt >= self.retries:
                raise Stop("%s could not be read: %s." % (self.url + "/" + path, reason))
            print("::warning::Reading %s failed (%s), trying again." % (path, reason))
            self._wait(attempt)
            attempt += 1

    def put_once(self, path, data):
        """Returns the status of one upload, or None when it broke off."""
        try:
            status, _ = self._send("PUT", path, data)
            return status, "HTTP %d" % status
        except Transient as error:
            return None, str(error)


class Upload:
    def __init__(self, repository, staging, version, signing_key, signing_password):
        self.repository = repository
        self.staging = staging
        self.version = version
        self.signing_key = signing_key
        self.signing_password = signing_password
        self.keyring = None
        self.outcomes = []

    def note(self, path, outcome):
        print("%-10s %s" % (outcome, path))
        self.outcomes.append((path, outcome))

    def conflict(self, path, why):
        raise Stop(
            "%s/%s %s. The repository refuses to overwrite it, so %s cannot be released any more: release a new version."
            % (self.repository.url, path, why, self.version)
        )

    # Files

    def ensure(self, local, path):
        """Makes the repository serve the content of local at path."""
        with open(local, "rb") as handle:
            data = handle.read()
        status, served = self.repository.get(path)
        if status == 200:
            self.compare(local, path, data, served)
            return
        if status != 404:
            raise Stop("%s/%s answered HTTP %d, so its state cannot be decided." % (self.repository.url, path, status))
        self.upload(local, path, data)

    def compare(self, local, path, data, served):
        if sha256(served) == sha256(data) or (is_checksum(path) and checksum_value(served) == checksum_value(data)):
            self.note(path, "unchanged")
            return
        if path.endswith(".asc") and self.signs(served, local[: -len(".asc")]):
            # Keep the signature the repository has, and the checksums of it that follow.
            with open(local, "wb") as handle:
                handle.write(served)
            for name, function in CHECKSUMS:
                sidecar = local + "." + name
                if os.path.exists(sidecar):
                    with open(sidecar, "w", encoding="ascii") as handle:
                        handle.write(function(served).hexdigest())
            self.note(path, "kept")
            return
        self.conflict(path, "already exists with other content than this build made")

    def upload(self, local, path, data, overwrite=False):
        attempt = 0
        while True:
            status, reason = self.repository.put_once(path, data)
            # A broken off or refused upload may still have been stored: look again.
            served_status, served = self.repository.get(path)
            if served_status == 200 and sha256(served) == sha256(data):
                self.note(path, "uploaded")
                return
            if status is not None and 200 <= status <= 299:
                raise Stop("%s/%s was uploaded, but the repository serves other content (HTTP %s)." % (self.repository.url, path, served_status))
            if served_status == 200 and not overwrite:
                self.conflict(path, "was stored incompletely when its upload broke off (%s)" % reason)
            if not is_retryable(status):
                raise Stop("The repository refused %s/%s: %s." % (self.repository.url, path, reason))
            if attempt >= self.repository.retries:
                raise Stop("%s/%s could not be uploaded in %d attempts: %s." % (self.repository.url, path, attempt + 1, reason))
            print("::warning::Uploading %s failed (%s), trying again." % (path, reason))
            self.repository._wait(attempt)
            attempt += 1

    # Signatures

    def signs(self, signature, artifact):
        if not self.signing_key or not os.path.exists(artifact) or shutil.which("gpg") is None:
            return False
        if self.keyring is None:
            self.keyring = tempfile.mkdtemp(prefix="kotlin-workflow-gpg-")
            os.chmod(self.keyring, 0o700)
            command = ["gpg", "--homedir", self.keyring, "--batch", "--quiet", "--pinentry-mode", "loopback"]
            if self.signing_password:
                secret = os.path.join(self.keyring, "passphrase")
                with open(secret, "w", encoding="utf-8") as handle:
                    handle.write(self.signing_password)
                command += ["--passphrase-file", secret]
            subprocess.run(command + ["--import"], input=self.signing_key.encode("utf-8"),
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        with tempfile.NamedTemporaryFile(suffix=".asc", delete=False) as handle:
            handle.write(signature)
            served = handle.name
        try:
            result = subprocess.run(["gpg", "--homedir", self.keyring, "--batch", "--quiet", "--verify", served, artifact],
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            return result.returncode == 0
        finally:
            os.unlink(served)

    def close(self):
        if self.keyring is not None:
            shutil.rmtree(self.keyring, ignore_errors=True)

    # Metadata

    def merged_metadata(self, path, staged):
        """The metadata to upload, or None when the repository already lists the version."""
        status, served = self.repository.get(path + "/" + METADATA)
        if status == 404:
            return staged
        if status != 200:
            raise Stop("%s/%s/%s answered HTTP %d." % (self.repository.url, path, METADATA, status))
        root = ElementTree.fromstring(served)
        versioning = root.find("versioning")
        if versioning is None:
            versioning = ElementTree.SubElement(root, "versioning")
        versions = versioning.find("versions")
        if versions is None:
            versions = ElementTree.SubElement(versioning, "versions")
        if any(element.text == self.version for element in versions.findall("version")):
            return None
        ElementTree.SubElement(versions, "version").text = self.version
        # As Gradle does: the version just published becomes the latest and the release.
        for name in ("latest", "release"):
            element = versioning.find(name)
            if element is None:
                element = ElementTree.Element(name)
                versioning.insert(0, element)
            element.text = self.version
        updated = versioning.find("lastUpdated")
        if updated is None:
            updated = ElementTree.SubElement(versioning, "lastUpdated")
        updated.text = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%d%H%M%S")
        indent(root)
        return b'<?xml version="1.0" encoding="UTF-8"?>\n' + ElementTree.tostring(root, encoding="utf-8") + b"\n"

    def publish_metadata(self, path):
        local = os.path.join(self.staging, *path.split("/"), METADATA)
        if not os.path.exists(local):
            raise Stop("The staged build left no %s for %s." % (METADATA, path))
        with open(local, "rb") as handle:
            content = self.merged_metadata(path, handle.read())
        if content is None:
            self.note(path + "/" + METADATA, "listed")
            return
        # The metadata first and its checksums after it, as Gradle uploads them.
        target = path + "/" + METADATA
        self.upload(None, target, content, overwrite=True)
        for name, function in CHECKSUMS:
            digest = function(content).hexdigest().encode("ascii")
            self.upload(None, target + "." + name, digest, overwrite=True)


def indent(element, level=0):
    space = "\n" + "  " * (level + 1)
    if len(element):
        if not element.text or not element.text.strip():
            element.text = space
        for child in element:
            indent(child, level + 1)
            if not child.tail or not child.tail.strip():
                child.tail = space
        element[-1].tail = "\n" + "  " * level


def base_of(name):
    stripped = True
    while stripped:
        stripped = False
        for suffix in SIDECARS:
            if name.endswith(suffix):
                name = name[: -len(suffix)]
                stripped = True
    return name


def file_order(name):
    base = base_of(name)
    if base.endswith(".pom"):
        return (2, name)
    if base.endswith(".module"):
        return (1, name)
    return (0, name)


def metadata_order(publications):
    artifacts = [publication["artifact"] for publication in publications]

    def is_root(publication):
        prefix = publication["artifact"] + "-"
        return any(other.startswith(prefix) for other in artifacts)

    return sorted(publications, key=is_root)


def summary(outcomes, version):
    target = os.environ.get("GITHUB_STEP_SUMMARY", "")
    if not target:
        return
    counts = {}
    for _, outcome in outcomes:
        counts[outcome] = counts.get(outcome, 0) + 1
    with open(target, "a", encoding="utf-8") as handle:
        handle.write("### Upload of %s\n\n" % version)
        handle.write("| Files | |\n|---|---|\n")
        for outcome in ("uploaded", "unchanged", "kept", "listed"):
            if outcome in counts:
                handle.write("| %s | %d |\n" % (outcome, counts[outcome]))
        if counts.get("unchanged") or counts.get("kept"):
            handle.write("\nAn earlier run had uploaded part of this release; it was resumed.\n")


def main():
    staging = environment("KW_STAGING_DIRECTORY")
    publications = json.loads(environment("KW_PUBLICATIONS"))
    version = environment("KW_VERSION")
    repository = Repository(
        environment("KW_REPOSITORY_URL"),
        environment("KW_MAVEN_USERNAME"),
        environment("KW_MAVEN_PASSWORD"),
        int(environment("KW_RETRIES", "4")),
        float(environment("KW_BACKOFF_SECONDS", "5")),
        float(environment("KW_REQUEST_TIMEOUT", "600")),
    )
    upload = Upload(repository, staging, version, os.environ.get("KW_SIGNING_KEY", ""), os.environ.get("KW_SIGNING_PASSWORD", ""))
    try:
        for publication in publications:
            path = publication["path"]
            directory = os.path.join(staging, *path.split("/"), version)
            if not os.path.isdir(directory):
                raise Stop("The staged build left nothing for %s %s." % (publication["artifact"], version))
            for name in sorted(os.listdir(directory), key=file_order):
                upload.ensure(os.path.join(directory, name), "%s/%s/%s" % (path, version, name))
        for publication in metadata_order(publications):
            upload.publish_metadata(publication["path"])
    finally:
        upload.close()
        summary(upload.outcomes, version)


if __name__ == "__main__":
    try:
        main()
    except Stop as stop:
        print("::error::%s" % stop)
        sys.exit(1)
