# CI Bootstrapping

In order to access repositories (read only access) in both our orgs, we need to create and install
a custom GH app. You'll need an org admin in each organisation for that.

## 1. The review GitHub App

The app already exists and is owned by the **teepublic** organisation:
**[claude-code-review-org-reader](https://github.com/organizations/teepublic/settings/apps/claude-code-review-org-reader)**
(settings, for teepublic owners and app managers; public page:
https://github.com/apps/claude-code-review-org-reader). It can't be moved to redbubble while it's
public, and it has to be public to be installed on both organisations.

The table below is how it's configured, for reference or if it ever needs recreating via
*Settings → Developer settings → GitHub Apps → New GitHub App*.

| Setting | Value |
| --- | --- |
| Webhook | Uncheck *Active* |
| Repository permissions | **Contents: Read-only** · **Metadata: Read-only** (mandatory) · **Pull requests: Read-only** · **Issues: Read-only** |
| Organization and account permissions | None |
| Where can this GitHub App be installed? | **Any account**, so it can be installed on both organisations |

After creating it:

1. Copy the **Client ID** from its settings page into the `APP_CLIENT_ID:` line of
   [`action.yml`](../action.yml). The ID isn't secret.
2. Under *Private keys*, **generate a private key**. This downloads a `.pem` file: you'll put it in
   AWS KMS in step 3, then delete the local file.

The app never posts anything: comments use each run's `GITHUB_TOKEN`.

## 2. Install the app on both organisations

From the [app's public page](https://github.com/apps/claude-code-review-org-reader), install it
on **redbubble** and on **teepublic**, choosing **All repositories** for each. That lets Claude
read any repository a PR refers to, and the redbubble installation covers
redbubble/claude-code-reviews-rules, which every review reads the rules from.

## 3. Put the app's key in AWS KMS

KMS signs the app's logins, and never gives the key out. The key and the role that signs with it are
the `reviewer-app-key` and `reviewer-role` stacks in
[claude-code-reviews-deploy](https://github.com/redbubble/claude-code-reviews-deploy), in the
production AWS account. `reviewer-role` only accepts pull request runs in redbubble and TeePublic
repositories that call [`review.yml`](../.github/workflows/review.yml) at `master`.

1. Deploy both stacks. The key starts empty.
2. Import the `.pem` file with your own AWS login, from a checkout of
   [claude-code-reviews-handler](https://github.com/redbubble/claude-code-reviews-handler), then
   delete the file:

   ```sh
   uv run scripts/import_app_key.py <key.pem> alias/claude-code-reviews-reviewer-app-production
   ```
3. Check that `APP_KEY_ID`, `APP_KEY_REGION` and `APP_SIGNER_ROLE` in [`action.yml`](../action.yml)
   name them. They aren't secret.

[KMS signing](https://github.com/redbubble/claude-code-reviews-handler/blob/master/docs/kms-signing.md)
in the handler repository explains how signing works, and how to replace a key.

Repositories that still [call the action as a step](configuration.md#moving-from-the-action-step) use
another of the app's private keys, from the organisation secret `REVIEW_APP_PRIVATE_KEY` (under
*Dependabot* too, for those that set `review-dependabot`). Once none do, delete the secrets, then
that key in the app's settings.

## 4. Allow the actions

If an organisation restricts which actions can run (*Settings → Actions → General*), allow
`redbubble/claude-code-reviews`, `redbubble/claude-code-reviews/.github/workflows/review.yml`,
`anthropics/claude-code-action`, `actions/checkout`, `actions/create-github-app-token` and
`actions/upload-artifact` (for the [findings record](findings.md)).

## 5. Atlassian service account

For `atlassian-read`. An Atlassian organisation admin sets this up in admin.atlassian.com.

1. **A group for its access**: under *Directory → Groups*, create `claude-review-readers`. Give
   it *Browse Projects* in the Jira permission schemes of the projects reviews should read, and
   *View* in the Confluence spaces they should read. Leave out restricted spaces: whatever this
   group can see may end up summarised in a PR comment.
2. **The service account**: *Directory → Service accounts → Create a service account*, named
   e.g. `claudecodereview`, with a description naming its owner and this repository. Give it
   Jira and Confluence access with the basic user role, and add it to `claude-review-readers`.
3. **Its OAuth credential**: on the service account, *Create credentials → OAuth 2.0*, with
   exactly the scopes `read:jira-work` and `read:page:confluence` (a granular scope: search for
   it). Scopes can't be changed after it's created. Copy the client ID and client secret: they're
   shown once. The client ID isn't secret: put it in the `CLIENT_ID:` line of
   [`action.yml`](../action.yml).
4. **Check it**, with an issue and a page the group can see. Get an access token, then read
   both with it. 401 means a wrong scope, and 404 a wrong cloud ID or no access to that issue or
   page:

   ```sh
   curl -X POST https://auth.atlassian.com/oauth/token -d grant_type=client_credentials -d client_id="$CLIENT_ID" -d client_secret="$CLIENT_SECRET"
   curl -H "Authorization: Bearer $ACCESS_TOKEN" "https://api.atlassian.com/ex/jira/<cloud ID>/rest/api/3/issue/PROJ-123?fields=summary"
   curl -H "Authorization: Bearer $ACCESS_TOKEN" "https://api.atlassian.com/ex/confluence/<cloud ID>/wiki/api/v2/pages/<page ID>"
   ```

   The cloud ID is in `atlassian-read`, or at `https://<site>.atlassian.net/_edge/tenant_info`.
5. **Store the client secret** in each of redbubble and teepublic as the organisation secret
   `ATLASSIAN_CLIENT_SECRET`, under *Settings → Secrets and variables → Actions*. For *Repository
   access*, choose the repositories that use the review (or all private repositories). For
   repositories that set `review-dependabot`, add it under *Dependabot* too: Dependabot's runs can't
   read Actions secrets.
6. **To replace it** (it may have leaked, or its owner left): create a new credential, update
   the secret in both organisations and the client ID in `action.yml`, then revoke the old one.
   Repositories that follow `master` get the new client ID on their next review.

## 6. Claude API login (workload identity federation)

The review exchanges the job's GitHub OIDC token for a short-lived Claude API token, so there's no
API key to store (see [Workload identity federation](configuration.md#workload-identity-federation)).
This is already set up. To recreate it, an admin of our Anthropic organisation goes to
[*Keys → Workload identity*](https://platform.claude.com/keys/workload-identity) in the Claude
Console, where *Connect workload* creates all three parts. Anthropic's
[GitHub Actions guide](https://platform.claude.com/docs/en/manage-claude/wif-providers/github-actions)
has the details.

1. **The issuer**, `github-actions`: the URL is `https://token.actions.githubusercontent.com`, with
   its keys (JWKS) found by OIDC discovery.
2. **The service account**, `claude-code-review`, with the *Developer* role. Add it to the
   `claude-code-review` workspace: the exchange fails if it isn't a member.
3. **The federation rule**, `claude-code-reviews`, from that issuer to that service account:

   | Setting | Value |
   | --- | --- |
   | CEL condition | `claims.repository_owner in ["redbubble", "TeePublic"]` |
   | Workspace | `claude-code-review` |
   | OAuth scope | `workspace:developer` |
   | Token lifetime | 10 minutes |

4. **Put the IDs in [`action.yml`](../action.yml)**, in the `anthropic_*_id:` lines of the review
   step: the organisation, the workspace (`wrkspc_…`), the rule (`fdrl_…`) and the service account
   (`svac_…`). They aren't secret.
5. **Check it** with a review: its log says it's using workload identity federation. If the
   exchange is refused, the *Authentication events* tab on the same page says why.

## 7. Datadog login (workload identity federation)

For the [metrics](metrics.md). Datadog gives each run an API key in exchange for its GitHub OIDC
token, if an intake mapping accepts the token. This is already set up too. To recreate it, someone
with Datadog's `workload_identity_federation_write` permission goes to
[*Organization Settings → Workload Identity Federation → Intake Mappings*](https://app.datadoghq.com/organization-settings/workload-identity-federation/intake-mappings).
[Datadog's guide](https://docs.datadoghq.com/account_management/workload_identity_federation/) has
the details.

1. **Create three mappings** with *New Mapping*, each with GitHub as the provider. There are two for
   TeePublic because GitHub names its older repositories without the numeric IDs. redbubble has only
   the newer format, so an older repository there needs switching to it (see
   [The API key](metrics.md#the-api-key)).

   | For | `sub` |
   | --- | --- |
   | redbubble | `repo:redbubble@131069/[^/:@]+@[0-9]+:pull_request` |
   | TeePublic, newer format | `repo:TeePublic@954318/[^/:@]+@[0-9]+:pull_request` |
   | TeePublic, older format | `repo:TeePublic/[^/:@]+:pull_request` |

2. **Add these claims to each one** with *Add claim*. Every claim has to match. The values are
   regular expressions matched against the whole claim, so keep the backslashes:

   | Claim | Value |
   | --- | --- |
   | `event_name` | `pull_request` |
   | `ref` | `refs/pull/[0-9]+/merge` |
   | `repository_owner_id` | `131069` for redbubble, `954318` for TeePublic |
   | `runner_environment` | `github-hosted` |
   | `workflow_ref` | `redbubble/[^/@]+/\.github/workflows/claude-code-review(-requested)?\.yml@refs/pull/[0-9]+/merge`, or the same starting with `TeePublic/` |

3. **Put the *Org UUID*** from the top of that page in the `DD_ORG:` line of
   [`action.yml`](../action.yml). It isn't secret, and it's the only Datadog value the action needs.
4. **Check it** with a review in each organisation: the last lines of its log say *Metrics for
   Datadog*, with no warning before them.

The other mapping there, for `claude-code-reviews-handler`, isn't used by the review.
