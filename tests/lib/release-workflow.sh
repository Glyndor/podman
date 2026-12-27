# shellcheck shell=bash
#
# What the suites of tests/workflows/release/ share when they read .github/workflows/release.yml: the rules that are
# run over the workflow (`violations`) and the copy of the workflows with one control broken (`sabotage`). Sourced, never
# run, with HERE and WORK set by the suite.

# violations <rule> [workflow-dir]: prints one line per violation of a rule over
# release.yml. The directory is a parameter so a rule can run on a copy that breaks
# it. A rule that cannot run prints "rule failed", so a crash is never read as none.
violations() {
	local file=release.yml
	case "$1" in pr-*) file=release-pr.yml ;; esac
	python3 - "$1" "${2:-$HERE/.github/workflows}/$file" 2>&1 <<'PY' || echo "rule failed"
import glob, json, os, re, sys, yaml

rule, path = sys.argv[1:3]
with open(path) as fh:
    jobs = yaml.safe_load(fh)["jobs"]
GUARD = "github.ref == 'refs/heads/main'"
# publish never runs in a rehearsal, and the check that ends a rehearsal runs only in one.
EXTRA = {"publish": " && needs.plan.outputs.dry_run != 'true'", "rehearsal": " && needs.plan.outputs.dry_run == 'true'"}
# The ways a workflow names a secret, shared by every rule that decides whether a job holds one. The same expressions
# and the same mention are read by the tooling-isolation rule in .github/workflows/reusable-workflow-lint.yml
# (reads_secrets): change the two together. An expression is the body of an expression written in double braces, in any
# string of the node, and the whole value of every `if:`. A mention of the context, in any case, that does not name one
# secret is read as the whole context. A string literal that contains the word counts too: failing closed there is accepted.
# The body of every expression in a string. An expression runs from its opening to the first closing pair outside a
# single-quoted literal (a quote is doubled inside one), and one that never closes runs to the end of the string: what
# does not parse is read as an expression, so the rule fails closed. The opening is built from parts so that this text
# holds none. Scanned by hand, in one pass: a regular expression for this backtracks exponentially on a run of quotes.
OPEN = "$" + "{{"
def bodies(text):
    out, at = [], 0
    while True:
        start = text.find(OPEN, at)
        if start < 0:
            return out
        k, quoted, end = start + len(OPEN), False, len(text)
        while k < len(text):
            c = text[k]
            if quoted:
                if c == "'":
                    if text.startswith("'", k + 1):
                        k += 2
                        continue
                    quoted = False
            elif c == "'":
                quoted = True
            elif text.startswith("}}", k):
                end = k
                break
            k += 1
        out.append(text[start + len(OPEN):end])
        if end >= len(text):
            return out
        at = end + 2
MENTION = re.compile(r"(?<![\w.-])secrets(?![\w-])", re.I)
# A secret named one by one: `secrets.NAME`, or the context with a quoted literal in brackets, spaces allowed. The NAME
# is kept as written.
NAMED = re.compile(r"""(?<![\w.-])secrets(?:\.([A-Za-z_][A-Za-z0-9_]*)|\s*\[\s*['"]([A-Za-z_][A-Za-z0-9_]*)['"]\s*\])""", re.I)
def strings(node):
    # Every string of a document, keys too, so that no place of a node can hide an expression.
    if isinstance(node, dict):
        for key, value in node.items():
            yield str(key)
            yield from strings(value)
    elif isinstance(node, list):
        for value in node:
            yield from strings(value)
    elif isinstance(node, str):
        yield node
def expressions(node):
    out = []
    for text in strings(node):
        out.extend(bodies(text))
    stack = [node]
    while stack:
        cur = stack.pop()
        if isinstance(cur, dict):
            for key, value in cur.items():
                if key == "if" and isinstance(value, str):
                    out.append(value)
                stack.append(value)
        elif isinstance(cur, list):
            stack.extend(cur)
    return out
def named(node):
    return [a or b for e in expressions(node) for a, b in NAMED.findall(e) if (a or b).upper() != "GITHUB_TOKEN"]
def whole(node):
    # A mention left once every secret named one by one is taken out: the bare context, a filter, a computed index, or
    # the context as an argument of a function.
    return any(MENTION.search(NAMED.sub("", e)) for e in expressions(node))
def signing(node):
    # A signing secret of this repository, named one by one or read as a whole.
    return whole(node) or any(n.upper().startswith("GLYNDOR_RELEASE") for n in named(node))

if rule == "guard":
    # plan, sign and publish always, and any other job that can write to the repository:
    # a dispatch from a branch must not tag or sign an unreviewed commit.
    needs = {"plan", "sign", "publish", "rehearsal"}
    for name, cfg in jobs.items():
        perms = cfg.get("permissions") or {}
        if perms.get("contents") == "write" or perms.get("attestations") == "write":
            needs.add(name)
    for name in sorted(needs):
        if name not in jobs:
            print(f"job {name} is missing")
        elif str(jobs[name].get("if", "")).strip() not in (GUARD, GUARD + EXTRA.get(name, "\0")):
            print(f"job {name} does not carry the main-only guard")
elif rule == "environment":
    # A secret that a workflow names is named by a job that declares the environment of this table for it. Every
    # workflow of the directory is read, not only release.yml, and the whole document: a secret named outside any job is
    # read by every job, so no environment can keep it away from a branch. The signing keys are released by the policy
    # of `release`. The private key of the release app is an organization secret: the job that names it declares
    # `release-pr`, whose policy admits `main` only, so that job cannot run from another branch. The environment does not
    # keep an organization secret away from a workflow file that a branch adds; only who can push a branch to this
    # repository can add one. A secret the table does not name is named too: the table has to be complete.
    import glob, os
    ENVIRONMENTS = {
        "GLYNDOR_RELEASE_ED25519_KEY": "release",
        "GLYNDOR_RELEASE_MLDSA65_KEY": "release",
        "PODMAN_BOT_PRIVATE_KEY": "release-pr",
    }
    for path in sorted(glob.glob(os.path.join(os.path.dirname(sys.argv[2]), "*.y*ml"))):
        fname = os.path.basename(path)
        doc = yaml.safe_load(open(path)) or {}
        for secret in sorted(set(named({k: v for k, v in doc.items() if k != "jobs"}))):
            print(f"{fname}: the workflow names the secret {secret} outside any job, where every job can read it")
        if whole({k: v for k, v in doc.items() if k != "jobs"}):
            print(f"{fname}: the workflow reads the secrets as a whole outside any job, where every job can read them")
        for name, cfg in (doc.get("jobs") or {}).items():
            if whole(cfg):
                print(f"{fname}: job {name} reads the secrets as a whole, so no environment of this table can release them one by one")
            if cfg.get("secrets") == "inherit":
                print(f"{fname}: job {name} hands every secret to the workflow it calls")
            for secret in named(cfg):
                # The name of a secret is not case sensitive in GitHub: the table is written
                # in upper case and the lookup follows it.
                want = ENVIRONMENTS.get(secret.upper())
                if want is None:
                    print(f"{fname}: job {name} names the secret {secret}, which no environment of this table releases")
                    continue
                if not cfg.get("environment"):
                    print(f"{fname}: job {name} names the secret {secret} and declares no environment")
                elif cfg.get("environment") != want:
                    print(f"{fname}: job {name} names the secret {secret} and declares the environment {cfg['environment']!r}, not {want}")
elif rule == "pr-guard":
    # The job that opens the release pull request runs on main only: a dispatch from another branch must not open a pull
    # request into main.
    if str(jobs.get("release", {}).get("if", "")).strip() != GUARD:
        print("release-pr.yml: job release does not carry the main-only guard")
elif rule == "pr-token":
    # The token of the release app is read by the one step that runs the pass. The step that mints it hands it over
    # through its outputs, and no other step of the job may read it.
    import json
    RUN = "Open the release pull request and let GitHub merge it"
    if not any(s.get("name") == RUN for s in jobs["release"]["steps"]):
        print(f"release-pr.yml: no step named {RUN!r} runs the pass")
    for step in jobs["release"]["steps"]:
        if "steps.app.outputs.token" in json.dumps(step) and step.get("name") != RUN:
            print(f"release-pr.yml: step {step.get('name')!r} reads the token of the app outside the run that opens the pull request")
elif rule == "pr-app":
    # The token of the release app is minted by the one step that names the app by its client id, read from the variable of
    # the repository. The action deprecates app-id: a step that passes it is refused here, and so is any other client id.
    MINT = "Mint a token for the release app"
    mint = [s for s in jobs["release"]["steps"] if s.get("name") == MINT]
    if len(mint) != 1:
        print(f"release-pr.yml: no step named {MINT!r} mints the token of the app")
    else:
        w = mint[0].get("with") or {}
        if "app-id" in w:
            print("release-pr.yml: the token step of the app passes app-id, which the action deprecates; it passes client-id")
        if w.get("client-id") != "${{ vars.PODMAN_BOT_CLIENT_ID }}":
            print(f"release-pr.yml: the token step of the app does not take client-id from vars.PODMAN_BOT_CLIENT_ID; it takes {w.get('client-id')!r}")
elif rule == "rehearsal":
    # A rehearsal reads no signing secret, attests nothing and creates nothing: the one job that
    # can hold a signing secret is sign, and it gives the step an empty string in a rehearsal.
    import json
    for name, cfg in jobs.items():
        text = json.dumps(cfg)
        # A job that hands every secret to the workflow it calls holds every signing secret.
        if name != "sign" and (signing(cfg) or cfg.get("secrets") == "inherit"):
            print(f"{name} reads a signing secret")
    sign_env = [s.get("env") or {} for s in jobs["sign"]["steps"]]
    keys = [e for e in sign_env if signing(e)]
    if len(keys) != 1:
        print(f"{len(keys)} steps of sign read the signing secrets, expected 1")
    else:
        for k, v in keys[0].items():
            if signing({k: v}) and not str(v).startswith("${{ needs.plan.outputs.dry_run != 'true' && "):
                print(f"{k} is read in a rehearsal")
    # The env of the job reaches every step of it: a signing key named there is in the
    # environment of every step of sign, and in a rehearsal it is the real key unless
    # the expression empties it.
    sign_job_env = jobs["sign"].get("env") or {}
    for k, v in sign_job_env.items():
        if signing({k: v}) and not str(v).startswith("${{ needs.plan.outputs.dry_run != 'true' && "):
            print(f"{k} is read in a rehearsal")
    r = jobs.get("rehearsal")
    if r is None:
        print("job rehearsal is missing")
    else:
        if (r.get("permissions") or {}) != {"contents": "read"}:
            print("rehearsal holds more than contents: read")
        for s in r["steps"]:
            if "attest" in str(s.get("uses", "")) or "release create" in str(s.get("run", "")):
                print("rehearsal attests or creates a release")
            if str(s.get("uses", "")).startswith("actions/checkout@") and "ref" in (s.get("with") or {}):
                print("rehearsal checks out a ref that is not the event's own")
elif rule == "attest":
    cfg = jobs["publish"]
    steps = cfg["steps"]
    perms = cfg.get("permissions") or {}
    for p in ("id-token", "attestations"):
        if perms.get(p) != "write":
            print(f"publish lacks {p}: write, which the attestation needs")
    hits = [i for i, s in enumerate(steps)
            if re.fullmatch(r"actions/attest-build-provenance@[0-9a-f]{40}", str(s.get("uses", "")))]
    if len(hits) != 1:
        print(f"{len(hits)} steps attest the build provenance, expected 1")
    else:
        i = hits[0]
        subject = str((steps[i].get("with") or {}).get("subject-path", ""))
        if subject != "${{ runner.temp }}/signed/*":
            print(f"the attestation subject is {subject!r}, not every file of the signed set")
        verify = [n for n, s in enumerate(steps) if s.get("name") == "Verify every signature against the published keys"]
        create = [n for n, s in enumerate(steps) if s.get("name") == "Create the release"]
        if not verify or not create or not (verify[0] < i < create[0]):
            print("the attestation is not between the verification of the signatures and the release")
        if any("GLYNDOR_RELEASE" in str(x.get("env", "")) for x in [cfg] + steps):
            print("publish holds a signing key")
elif rule == "previous":
    # What the plan read about the newest release reaches the signing step as it was
    # read: a literal there would decide the downgrade rule for every run.
    want = "${{ steps.p.outputs.previous_mldsa }}"
    if str((jobs["plan"].get("outputs") or {}).get("previous_mldsa", "")) != want:
        print(f"plan does not hand on previous_mldsa as {want}")
    want = "${{ needs.plan.outputs.previous_mldsa }}"
    if str((jobs["sign"].get("env") or {}).get("PREVIOUS_MLDSA", "")) != want:
        print(f"sign does not take PREVIOUS_MLDSA from {want}")
elif rule == "checkout":
    # No job of release.yml checks out a ref it was handed: the checkout is the commit of the event, and the jobs that
    # sign and publish compare it with the commit the plan resolved in the very next step, before any code of the
    # repository runs. A ref taken from an output is what CodeQL reads as untrusted code in a job that uploads an artifact.
    for name, cfg in jobs.items():
        for s in cfg.get("steps") or []:
            if str(s.get("uses", "")).startswith("actions/checkout@") and "ref" in (s.get("with") or {}):
                print(f"{name} checks out a ref")
    for name in ("sign", "publish"):
        cfg = jobs[name]
        steps = cfg["steps"]
        at = [i for i, s in enumerate(steps) if str(s.get("uses", "")).startswith("actions/checkout@")]
        if len(at) != 1:
            print(f"{name} has {len(at)} checkouts, expected 1")
            continue
        nxt = steps[at[0] + 1]
        run = str(nxt.get("run", ""))
        if "git rev-parse HEAD" not in run or '"$SHA"' not in run or "exit 1" not in run:
            print(f"{name}: the step after the checkout does not refuse a HEAD that is not the commit the plan resolved")
        if str((cfg.get("env") or {}).get("SHA", "")) != "${{ needs.plan.outputs.sha }}":
            print(f"{name} does not take SHA from the plan")
elif rule == "isolation":
    # What a job that signs or publishes may do with what the build jobs handed it. The
    # artifacts are third-party output: they are downloaded one by name, outside the
    # checkout, and nothing that runs while a key is in the environment installs, imports
    # or starts an interpreter in the directory that holds them.
    for name in ("sign", "publish"):
        for step in jobs[name]["steps"]:
            label = step.get("name") or step.get("uses") or "a step"
            with_ = step.get("with") or {}
            is_download = str(step.get("uses", "")).startswith("actions/download-artifact")
            if is_download:
                # The signer takes one artifact by the id the step before looked up in this run, and the download
                # checks the digest GitHub recorded for it; publish takes the one the signer made, by name. A
                # pattern, a list of ids or a name for the signer would take whatever matched.
                ids = str(with_.get("artifact-ids", ""))
                if name == "sign":
                    if not re.fullmatch(r"\$\{\{ needs\.(build-amd64|build-arm64|rpm|pacman)\.outputs\.artifact_id \}\}", ids):
                        print(f"{name}: a download takes no artifact by the id a build job reported")
                    if with_.get("name") or with_.get("pattern"):
                        print(f"{name}: a download takes artifacts by name or pattern")
                    if with_.get("digest-mismatch") != "error":
                        print(f"{name}: a download does not fail on a digest that differs")
                else:
                    if not with_.get("name"):
                        print(f"{name}: a download takes no artifact by name")
                    if ids or with_.get("pattern"):
                        print(f"{name}: a download takes more than one artifact")
                if "merge-multiple" in with_ and not (name == "sign" and ids):
                    print(f"{name}: {label} merges artifacts into one directory")
                if not str(with_.get("path", "")).startswith("${{ runner.temp }}/"):
                    print(f"{name}: a download goes somewhere other than runner.temp")
            run = str(step.get("run", ""))
            # The env of the job reaches every step of it: a key named there is in the
            # environment of this step too.
            keyed = signing(step.get("env") or {}) or signing(jobs[name].get("env") or {})
            if keyed and re.search(r"\bpip\b|-m venv", run):
                print(f"{name}: {label} installs or builds an environment with a key in the environment")
            if keyed and re.search(r"working-directory", str(step)) and re.search(r"built|signed|stage", str(step.get("working-directory", ""))):
                print(f"{name}: {label} runs in a directory that holds artifacts")
            for line in run.split("\n"):
                code = line.split("#", 1)[0]
                if re.search(r'(?:"\$py"|\bpython3?)\s', code) and " -I " not in code:
                    print(f"{name}: {label} starts Python without -I: {code.strip()[:60]}")
PY
}

# sabotage <file> <old> <new> <dir>: a copy of the workflows in <dir> with <old>
# replaced by <new> exactly once. A replacement that changes nothing is reported, so
# a rule is never judged against a copy that still has the control in it.
sabotage() {
	rm -rf "$4"; mkdir -p "$4"; cp "$HERE"/.github/workflows/*.yml "$4/"
	python3 - "$4/$1" "$2" "$3" <<'PY' || echo "SABOTAGE INERT"
import sys
path, old, new = sys.argv[1:4]
text = open(path).read()
if text.count(old) != 1:
    sys.exit(f"{old!r} occurs {text.count(old)} times in {path}")
open(path, "w").write(text.replace(old, new))
PY
}
