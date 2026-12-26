#!/usr/bin/env python3
"""Gets the review's read-only tokens from its GitHub App, without having the App's private key.

    python3 -I app-token.py create rb=redbubble tp=teepublic >> "$GITHUB_OUTPUT"
    python3 -I app-token.py revoke    # the tokens in $RB_TOKEN and $TP_TOKEN

create:
1. GitHub Actions gives this run an identity token that names the organisation, workflow and event.
2. AWS exchanges it for 15-minute credentials for the reviewer role, which can only sign.
3. AWS KMS, which holds the App's private key, signs the App's login.
4. GitHub exchanges that login for a token for each organisation's installation.

The AWS credentials are only in this process and the aws command it runs: nothing is written to disk
or to the job's environment, so later steps don't have them. Writes <name>=<token> lines to stdout,
and the commands that mask the tokens in the log to stderr. Python's standard library only.
"""

import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ElementTree

GITHUB_API = "https://api.github.com"
STS_NAMESPACE = {"sts": "https://sts.amazonaws.com/doc/2011-06-15/"}
ATTEMPTS = 3


class RequestFailed(Exception):
    pass


def fetch(url, headers=None, data=None, method=None):
    # Only the host and path in errors: a query string could carry something private.
    where = urllib.parse.urlsplit(url)
    where = where.netloc + where.path
    for attempt in range(1, ATTEMPTS + 1):
        request = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            with error:
                detail = " ".join(error.read().decode(errors="replace")[:500].split())
            failure = f"{where} answered {error.code}: {detail}"
            retry = error.code == 429 or error.code >= 500
        except OSError as error:
            failure = f"{where} couldn't be reached: {error}"
            retry = True
        if not retry or attempt == ATTEMPTS:
            raise RequestFailed(failure)
        time.sleep(2 * attempt)


def identity_token():
    url = os.environ.get("ACTIONS_ID_TOKEN_REQUEST_URL")
    if not url:
        raise RequestFailed(
            "GitHub gave the job no OIDC token, which the review needs to log in. Add id-token: write "
            "to the job's permissions. GitHub doesn't give one to some runs even then, such as fork "
            "pull requests', and those can't be reviewed"
        )
    bearer = os.environ["ACTIONS_ID_TOKEN_REQUEST_TOKEN"]
    answer = fetch(url + "&audience=sts.amazonaws.com", {"Authorization": f"Bearer {bearer}"})
    return json.loads(answer)["value"]


def aws_credentials(role, region, token):
    form = urllib.parse.urlencode({
        "Action": "AssumeRoleWithWebIdentity",
        "Version": "2011-06-15",
        "RoleArn": role,
        "RoleSessionName": f"review-{os.environ.get('GITHUB_RUN_ID', 'local')}",
        "DurationSeconds": "900",
        "WebIdentityToken": token,
    }).encode()
    try:
        answer = fetch(f"https://sts.{region}.amazonaws.com/", data=form)
    except RequestFailed as error:
        raise RequestFailed(
            f"AWS didn't let this run sign as the review App. It only accepts pull request runs that "
            f"call redbubble/claude-code-reviews/.github/workflows/review.yml@master, not this action "
            f"as a step: {error}"
        ) from None
    credentials = ElementTree.fromstring(answer).find(".//sts:Credentials", STS_NAMESPACE)

    def value(name):
        return credentials.find(f"sts:{name}", STS_NAMESPACE).text

    return {
        "AWS_ACCESS_KEY_ID": value("AccessKeyId"),
        "AWS_SECRET_ACCESS_KEY": value("SecretAccessKey"),
        "AWS_SESSION_TOKEN": value("SessionToken"),
        "AWS_REGION": region,
    }


def kms_sign(message, key_id, credentials):
    command = [
        "aws", "kms", "sign", "--key-id", key_id, "--message-type", "RAW",
        "--signing-algorithm", "RSASSA_PKCS1_V1_5_SHA_256",
        "--cli-binary-format", "base64", "--message", base64.b64encode(message).decode(),
        "--query", "Signature", "--output", "text",
    ]
    env = {"PATH": os.environ["PATH"], **credentials}
    result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=60)
    if result.returncode:
        raise RequestFailed(f"KMS didn't sign: {' '.join(result.stderr.split())}")
    return base64.b64decode(result.stdout)


def base64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def app_login(client_id, sign, now):
    # Backdated a minute for clock drift; GitHub allows at most 10 minutes.
    header = {"alg": "RS256", "typ": "JWT"}
    claims = {"iat": now - 60, "exp": now + 540, "iss": client_id}
    message = b".".join(base64url(json.dumps(part).encode()) for part in (header, claims))
    return (message + b"." + base64url(sign(message))).decode()


def github(path, token, data=None, method=None):
    return fetch(GITHUB_API + path, {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    }, data, method)


def create(organisations):
    credentials = aws_credentials(
        os.environ["APP_SIGNER_ROLE"], os.environ["APP_KEY_REGION"], identity_token()
    )
    login = app_login(
        os.environ["APP_CLIENT_ID"],
        lambda message: kms_sign(message, os.environ["APP_KEY_ID"], credentials),
        int(time.time()),
    )
    for name, organisation in organisations:
        installation = json.loads(github(f"/orgs/{organisation}/installation", login))["id"]
        # Everything the App can read in the organisation: a review can refer to any repository.
        path = f"/app/installations/{installation}/access_tokens"
        token = json.loads(github(path, login, b"{}"))["token"]
        print(f"::add-mask::{token}", file=sys.stderr, flush=True)
        # At once, so that if the next one fails, the revoke step still has this one.
        print(f"{name}={token}", flush=True)


def revoke():
    for name in ("RB_TOKEN", "TP_TOKEN"):
        token = os.environ.get(name)
        if not token:
            continue
        try:
            github("/installation/token", token, method="DELETE")
        except RequestFailed as error:
            print(f"::warning::Couldn't revoke {name}, which expires within an hour: {error}")


def main(arguments):
    if arguments == ["revoke"]:
        revoke()
    elif arguments[:1] == ["create"] and arguments[1:] and all("=" in a for a in arguments[1:]):
        try:
            create([argument.split("=", 1) for argument in arguments[1:]])
        except RequestFailed as error:
            print(f"::error::{error}", file=sys.stderr)
            return 1
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
