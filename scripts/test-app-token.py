#!/usr/bin/env python3
"""Tests scripts/app-token.py, with no network or AWS login: a stub for each service it calls, and a
stub aws command that signs with a throwaway key. Needs only Python and openssl. Run it after
changing that script:

    python3 scripts/test-app-token.py
"""

import base64
import contextlib
import importlib.util
import io
import json
import os
import subprocess
import tempfile
import unittest
import urllib.error
import urllib.parse
from pathlib import Path
from unittest import mock

spec = importlib.util.spec_from_file_location("app_token", Path(__file__).with_name("app-token.py"))
app_token = importlib.util.module_from_spec(spec)
spec.loader.exec_module(app_token)

STS_ANSWER = b"""<AssumeRoleWithWebIdentityResponse xmlns="https://sts.amazonaws.com/doc/2011-06-15/">
<AssumeRoleWithWebIdentityResult><Credentials><AccessKeyId>access</AccessKeyId>
<SecretAccessKey>secret</SecretAccessKey><SessionToken>session</SessionToken></Credentials>
</AssumeRoleWithWebIdentityResult></AssumeRoleWithWebIdentityResponse>"""

# Signs what it's asked to, and records its arguments and environment.
AWS_STUB = """#!/bin/bash
dir=$(dirname "$0")
printf '%s\\n' "$@" > "$dir/args"
env > "$dir/env"
[ -e "$dir/refuse" ] && { echo "AccessDeniedException: no" >&2; exit 254; }
while [ "$1" != --message ]; do shift; done
printf '%s' "$2" | openssl base64 -d -A | openssl dgst -sha256 -sign "$dir/key.pem" | openssl base64 -A
"""


def decode(part):
    return base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))


class AppToken(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.dir = Path(directory.name)
        subprocess.run(["openssl", "genrsa", "-out", self.dir / "key.pem", "2048"], check=True, capture_output=True)
        subprocess.run(["openssl", "rsa", "-in", self.dir / "key.pem", "-pubout", "-out", self.dir / "pub.pem"],
                       check=True, capture_output=True)
        (self.dir / "aws").write_text(AWS_STUB)
        (self.dir / "aws").chmod(0o755)
        self.environment = {
            "PATH": f"{self.dir}:{os.environ['PATH']}",
            "ACTIONS_ID_TOKEN_REQUEST_URL": "https://github.test/token?v=1",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "bearer",
            "APP_CLIENT_ID": "client",
            "APP_KEY_ID": "alias/key",
            "APP_KEY_REGION": "us-east-1",
            "APP_SIGNER_ROLE": "arn:role",
            "SOMETHING_PRIVATE": "private",
        }
        self.requests = []
        # URL, or method and URL, to a list of failures to give first.
        self.failures = {}

    def urlopen(self, request, timeout):
        url = request.full_url
        self.requests.append(request)
        failures = self.failures.get(url, [])
        if failures:
            failure = failures.pop(0)
            if isinstance(failure, int):
                raise urllib.error.HTTPError(url, failure, "", {}, io.BytesIO(b'{"message":\n"refused"}'))
            raise failure
        answers = {
            "https://github.test/token?v=1&audience=sts.amazonaws.com": b'{"value": "identity"}',
            "https://sts.us-east-1.amazonaws.com/": STS_ANSWER,
            "https://api.github.com/orgs/redbubble/installation": b'{"id": 1}',
            "https://api.github.com/orgs/teepublic/installation": b'{"id": 2}',
            "https://api.github.com/app/installations/1/access_tokens": b'{"token": "token-1"}',
            "https://api.github.com/app/installations/2/access_tokens": b'{"token": "token-2"}',
            "https://api.github.com/installation/token": b"",
        }
        return contextlib.closing(io.BytesIO(answers[url]))

    def run_script(self, *arguments):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.dict(os.environ, self.environment, clear=True), \
                mock.patch.object(app_token.urllib.request, "urlopen", self.urlopen), \
                mock.patch.object(app_token.time, "sleep"), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = app_token.main(list(arguments))
        return code, out.getvalue(), err.getvalue()

    def create(self):
        return self.run_script("create", "rb=redbubble", "tp=teepublic")

    def urls(self):
        return [request.full_url for request in self.requests]

    def test_gives_a_masked_token_for_each_organisation(self):
        code, out, err = self.create()
        self.assertEqual((code, out), (0, "rb=token-1\ntp=token-2\n"))
        self.assertEqual(err, "::add-mask::token-1\n::add-mask::token-2\n")

    def test_login_is_signed_by_the_key_and_short(self):
        self.create()
        login = self.requests[2].get_header("Authorization").removeprefix("Bearer ")
        header, claims, signature = login.split(".")
        (self.dir / "signature").write_bytes(decode(signature))
        subprocess.run(["openssl", "dgst", "-sha256", "-verify", self.dir / "pub.pem", "-signature",
                        self.dir / "signature"], input=f"{header}.{claims}".encode(), check=True, capture_output=True)
        self.assertEqual(json.loads(decode(header)), {"alg": "RS256", "typ": "JWT"})
        claims = json.loads(decode(claims))
        self.assertEqual(claims["iss"], "client")
        self.assertEqual(claims["exp"] - claims["iat"], 600)

    def test_asks_aws_for_the_role_with_the_identity_token(self):
        self.create()
        form = dict(urllib.parse.parse_qsl(self.requests[1].data.decode()))
        self.assertEqual((form["RoleArn"], form["WebIdentityToken"], form["DurationSeconds"]), ("arn:role", "identity", "900"))

    def test_aws_command_gets_the_role_and_nothing_else_private(self):
        self.create()
        environment = (self.dir / "env").read_text()
        self.assertIn("AWS_SESSION_TOKEN=session", environment)
        self.assertNotIn("private", environment)
        self.assertNotIn("bearer", environment)
        arguments = (self.dir / "args").read_text().splitlines()
        self.assertEqual(arguments[arguments.index("--key-id") + 1], "alias/key")
        self.assertEqual(arguments[arguments.index("--signing-algorithm") + 1], "RSASSA_PKCS1_V1_5_SHA_256")

    def test_no_identity_token_says_what_to_add(self):
        del self.environment["ACTIONS_ID_TOKEN_REQUEST_URL"]
        code, out, err = self.create()
        self.assertEqual((code, out, self.requests), (1, "", []))
        self.assertIn("::error::", err)
        self.assertIn("id-token: write", err)

    def test_refused_by_aws_names_the_workflow_and_isnt_retried(self):
        self.failures["https://sts.us-east-1.amazonaws.com/"] = [403]
        code, out, err = self.create()
        self.assertEqual((code, out, len(self.requests)), (1, "", 2))
        self.assertIn("review.yml@master", err)
        self.assertEqual(err.count("\n"), 1)

    def test_refused_by_kms(self):
        (self.dir / "refuse").touch()
        code, out, err = self.create()
        self.assertEqual((code, out), (1, ""))
        self.assertIn("::error::KMS didn't sign: AccessDeniedException", err)

    def test_retries_an_outage(self):
        url = "https://api.github.com/orgs/redbubble/installation"
        self.failures[url] = [502, urllib.error.URLError("reset")]
        code, out, _ = self.create()
        self.assertEqual((code, out, self.urls().count(url)), (0, "rb=token-1\ntp=token-2\n", 3))

    def test_gives_up_on_a_long_outage(self):
        url = "https://api.github.com/orgs/redbubble/installation"
        self.failures[url] = [502] * 5
        code, _, err = self.create()
        self.assertEqual((code, self.urls().count(url)), (1, 3))
        self.assertIn("answered 502", err)

    def test_keeps_the_first_token_when_the_second_fails(self):
        self.failures["https://api.github.com/orgs/teepublic/installation"] = [404]
        code, out, _ = self.create()
        self.assertEqual((code, out), (1, "rb=token-1\n"))

    def test_revokes_the_tokens_it_has(self):
        self.environment.update(RB_TOKEN="token-1", TP_TOKEN="")
        self.assertEqual(self.run_script("revoke"), (0, "", ""))
        [request] = self.requests
        self.assertEqual((request.get_method(), request.full_url, request.get_header("Authorization")),
                         ("DELETE", "https://api.github.com/installation/token", "Bearer token-1"))

    def test_failing_to_revoke_only_warns(self):
        self.environment.update(RB_TOKEN="token-1", TP_TOKEN="token-2")
        self.failures["https://api.github.com/installation/token"] = [401]
        code, out, _ = self.run_script("revoke")
        self.assertEqual((code, len(self.requests)), (0, 2))
        self.assertIn("::warning::Couldn't revoke RB_TOKEN", out)
        self.assertNotIn("token-1", out)

    def test_refuses_other_arguments(self):
        for arguments in ((), ("create",), ("create", "redbubble"), ("delete",)):
            self.assertEqual(self.run_script(*arguments)[0], 2)


if __name__ == "__main__":
    unittest.main()
