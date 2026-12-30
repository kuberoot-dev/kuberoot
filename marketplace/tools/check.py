#!/usr/bin/env python3
"""Checks of the kuberoot catalog that `cozypkg validate` does not make.

    check.py              every check, then every check on a broken copy
    check.py --only-tree  the checks alone

Each check comes with the mistakes it has to notice: a copy of the catalog is
broken in one place, and the check must fail on it. Needs helm and PyYAML.
"""
import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

import yaml

HERE = pathlib.Path(__file__).resolve().parent
MARKETPLACE = HERE.parent
APPS = "repos/kuberoot/packages/apps"
RD = "repos/kuberoot/packages/system/kuberoot-rd"
SOURCE = "repos/kuberoot/packages/sources/kuberoot.yaml"
INDEX = "index/kuberoot.yaml"
INDEX_FIELDS = {"name", "ociRef", "version", "description", "homepage", "maintainer", "tags", "signing"}
SITES = ("kuberoot-handbook", "kuberoot-lab")
RELEASES = re.compile(r"^ghcr\.io/kuberoot-dev/kuberoot/[a-z-]+:(v\d+\.\d+\.\d+)$")


class Wrong(Exception):
    """What a check found."""


def need(condition: object, message: str) -> None:
    if not condition:
        raise Wrong(message)


def load(path: pathlib.Path):
    return yaml.safe_load(path.read_text(encoding="utf-8"))


def render(root: pathlib.Path, app: str, *args: str, name: str = "demo") -> list[dict]:
    """The objects of an application; Wrong when helm refuses."""
    done = subprocess.run(
        ["helm", "template", name, str(root / APPS / app), "--namespace", "tenant-demo", *args],
        capture_output=True, text=True, check=False)
    need(done.returncode == 0, f"{app}: {done.stderr.strip()}")
    return [d for d in yaml.safe_load_all(done.stdout) if d]


def refused(root: pathlib.Path, app: str, *args: str, name: str = "demo") -> bool:
    try:
        render(root, app, *args, name=name)
    except Wrong:
        return True
    return False


def artifacts(root: pathlib.Path) -> dict[str, dict]:
    """Components by the artifact name Cozystack will give them."""
    source = load(root / SOURCE)
    variants = source["spec"]["variants"]
    need(len(variants) == 1, "the PackageSource must have one variant")
    base = f"{source['metadata']['name']}-{variants[0]['name']}".replace(".", "-")
    return {f"{base}-{c['name']}": c for c in variants[0]["components"]}


def components(root):
    """The PackageSource names every chart, and only charts that exist."""
    packages = root / "repos/kuberoot/packages"
    listed = {c["path"] for c in artifacts(root).values()}
    there = {str(p.parent.relative_to(packages)) for p in packages.glob("*/*/Chart.yaml")}
    need(listed == there, f"PackageSource and charts differ: {sorted(listed ^ there)}")
    for name, component in artifacts(root).items():
        need(("install" in component) == component["path"].endswith("-rd"), f"{name}: only the catalog entries are installed")


def definitions(root):
    """The catalog entries are generated and refer to artifacts that exist."""
    done = subprocess.run([sys.executable, str(HERE / "gen-appdefs.py"), "--check", str(root / RD)],
                          capture_output=True, text=True, check=False)
    need(done.returncode == 0, done.stderr.strip())
    names = artifacts(root)
    entries = [load(p) for p in (root / RD / "cozyrds").glob("*.yaml")]
    for entry in entries:
        chart = entry["spec"]["release"]["chartRef"]["name"]
        need(chart in names, f"{entry['metadata']['name']}: there is no artifact {chart}")
        need(names[chart]["name"] == entry["metadata"]["name"], f"{entry['metadata']['name']} refers to {chart}")
        need(entry["metadata"]["name"].startswith(("kuberoot", "kubepkg")), "definitions are cluster-wide and need the project's name")
    apps = {p.name for p in (root / APPS).iterdir()}
    need({e["metadata"]["name"] for e in entries} == apps, "not every application has a catalog entry")


def visible(root):
    """What the dashboard is told to show has the names the charts give."""
    for app, args in (("kuberoot", ()), ("kuberoot-handbook", ("--set", "host=x.example")), ("kuberoot-lab", ("--set", "host=x.example"))):
        spec = load(root / RD / "cozyrds" / f"{app}.yaml")["spec"]
        name = spec["release"]["prefix"] + "demo"
        objects = render(root, app, *args, name=name)
        rendered = {(o["kind"], o["metadata"]["name"]) for o in objects}
        # kuberoot-provisioner makes the Secrets; its Role names them.
        for role in (o for o in objects if o["kind"] == "Role" and o["metadata"]["name"].endswith("-provisioner")):
            rendered |= {("Secret", n) for rule in role["rules"] if "secrets" in rule["resources"] for n in rule.get("resourceNames", [])}
        for field, kind in (("secrets", "Secret"), ("services", "Service"), ("ingresses", "Ingress")):
            for selector in spec.get(field, {}).get("include", []):
                for wanted in selector["resourceNames"]:
                    wanted = wanted.replace("{{ .name }}", "demo")
                    need((kind, wanted) in rendered, f"{app}: the entry shows {kind} {wanted}, which the chart does not make")


def workbench(root):
    """The releases of the workbench refer to artifacts and pass values their charts accept."""
    names = artifacts(root)
    releases = render(root, "kuberoot-workbench", "--set", "distribution=edge,storageClass=replicated,labHost=lab.example")
    need(len(releases) == 3, f"the workbench orders {len(releases)} parts")
    for release in releases:
        need(release["kind"] == "HelmRelease", f"the workbench made a {release['kind']}")
        chart = release["spec"]["chartRef"]["name"]
        need(chart in names, f"{release['metadata']['name']}: there is no artifact {chart}")
        app = names[chart]["name"]
        schema = json.loads((root / APPS / app / "values.schema.json").read_text(encoding="utf-8"))
        unknown = set(release["spec"]["values"]) - set(schema["properties"])
        need(not unknown, f"{app} has no values {sorted(unknown)}")
        with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
            yaml.safe_dump(release["spec"]["values"], f)
            f.flush()
            render(root, app, "--values", f.name, name=release["spec"]["releaseName"])
    need(refused(root, "kuberoot-workbench", "--set", "cluster=false,handbook=false,lab=false"), "an empty workbench was accepted")


def packages(root):
    """The order of kubepkg refers to the chart in this repository and passes values that chart has."""
    need(refused(root, "kubepkg"), "kubepkg was accepted without a cluster")
    extra = '[{"name":"own","url":"https://packages.example.org/index.yaml","publicKeys":["key"]}]'
    release, = render(root, "kubepkg", "--set", "cluster=apps", "--set-json", f"repositories={extra}")
    spec, names = release["spec"], artifacts(root)
    chart = names.get(spec["chartRef"]["name"])
    need(chart, f"there is no artifact {spec['chartRef']['name']}")
    own = load(root / "repos/kuberoot/packages" / chart["path"] / "values.yaml")
    unknown = set(spec["values"]) - set(own)
    need(not unknown, f"the chart of kubepkg has no values {sorted(unknown)}")
    need(isinstance(spec["values"]["imagePolicy"], str), "imagePolicy reaches the chart as a boolean")
    need([r["name"] for r in spec["values"]["repositories"]] == ["main", "own"], "a repository was lost")
    need("BEGIN PUBLIC KEY" in spec["values"]["repositories"][0]["publicKeys"][0], "the project's repository has no key")
    need(spec["kubeConfig"]["secretRef"]["name"] == "kubernetes-apps-admin-kubeconfig", "the kubeconfig is not the one Cozystack makes")
    version = load(root / APPS / "kubepkg/Chart.yaml")["appVersion"]
    copy = load(root / "repos/kuberoot/packages" / chart["path"] / "Chart.yaml")
    need(copy["version"] == copy["appVersion"] == version, f"the application says kubepkg {version}, its chart is {copy['version']}")


def waiting(root):
    """An application that makes HelmReleases does not wait for them."""
    for path in (root / APPS).iterdir():
        args = ("--set", "cluster=apps") if path.name == "kubepkg" else ()
        if any(o["kind"] == "HelmRelease" for o in render(root, path.name, *args)):
            entry = load(root / RD / "cozyrds" / f"{path.name}.yaml")
            need(entry["spec"]["release"].get("waitStrategy") == "legacy",
                 f"{path.name} waits for the releases it makes, and a few orders at once stop helm-controller")


def defaults(schema: dict):
    """The default values a schema describes."""
    if schema.get("type") == "object" and "properties" in schema and "default" not in schema:
        return {k: defaults(v) for k, v in schema["properties"].items()}
    return schema.get("default")


def schemas(root):
    """Schemas and values.yaml describe the same values, and the root stays open."""
    for chart in sorted((root / APPS).iterdir()):
        schema = json.loads((chart / "values.schema.json").read_text(encoding="utf-8"))
        need("additionalProperties" not in schema, f"{chart.name}: Cozystack adds keys at the root, which must stay open")
        need(defaults(schema) == load(chart / "values.yaml"), f"{chart.name}: values.yaml and the defaults of its schema differ")
        documented = set(re.findall(r"## @param \{[^}]*\} \[?(\w+)", (chart / "values.yaml").read_text(encoding="utf-8")))
        need(documented == set(schema["properties"]), f"{chart.name}: undocumented values {sorted(documented ^ set(schema['properties']))}")
        needed = ("--set", "cluster=apps") if chart.name == "kubepkg" else ()
        render(root, chart.name, *needed, "--set-json", '_cluster={"a":1}', "--set-json", '_namespace={"b":2}')


def distributions(root):
    """What can be ordered is what files/distributions.yaml describes, and every one renders."""
    described = load(root / APPS / "kuberoot/files/distributions.yaml")
    for app in ("kuberoot", "kuberoot-workbench"):
        schema = json.loads((root / APPS / app / "values.schema.json").read_text(encoding="utf-8"))
        need(set(schema["properties"]["distribution"]["enum"]) == set(described), f"{app}: the schema offers other distributions than files/distributions.yaml")
    versions = set()
    for name, one in described.items():
        found = RELEASES.match(one["image"])
        need(found and f"/{name}:" in one["image"], f"{name} has the image {one['image']}")
        versions.add(found[1])
        objects = render(root, "kuberoot", "--set", f"distribution={name},nodes={one['maxNodes']}")
        machines = [o for o in objects if o["kind"] == "VirtualMachine"]
        need(len(machines) == one["maxNodes"], f"{name} on {one['maxNodes']} nodes has {len(machines)} machines")
        volumes = {v["name"]: v for v in machines[0]["spec"]["template"]["spec"]["volumes"]}
        need(volumes["media"]["containerDisk"]["image"] == one["image"], f"{name} boots another image")
        ports = {p["port"] for o in objects if o["kind"] == "Service" for p in o["spec"]["ports"]}
        need(ports == {6443, *one.get("ports", {}).values()}, f"{name} serves {ports}")
    versions.add(RELEASES.match(load(root / APPS / "kuberoot/values.yaml")["provisionerImage"])[1])
    versions.add("v" + load(root / APPS / "kuberoot/Chart.yaml")["appVersion"])
    need(len(versions) == 1, f"the images are of several releases: {sorted(versions)}")


def limits(root):
    """The cluster refuses sizes that can't work, before a machine starts."""
    for bad in ("nodes=2", "distribution=debian", "distribution=router,nodes=3", "memory=1Gi", "memory=4G", "diskSize=5Gi",
                "memoryRequest=5Gi", "nodes=3,storageClass=replicated", "args[0]=init=/bin/sh", "host=a b"):
        need(refused(root, "kuberoot", "--set", bad), f"kuberoot accepted {bad}")
    need(refused(root, "kuberoot", name="x" * 51), "kuberoot accepted a name its nodes can't have")


def secrets(root):
    """No key is in the chart's objects, and the provisioner reaches only what is its order's."""
    objects = render(root, "kuberoot", "--set", "nodes=3")
    need(not any(o["kind"] == "Secret" for o in objects), "the chart makes a Secret; the provisioner should")
    need("PRIVATE KEY" not in json.dumps(objects), "a private key is in the chart's objects")
    role = next(o for o in objects if o["kind"] == "Role" and o["metadata"]["name"] == "demo-provisioner")
    for rule in role["rules"]:
        # A name can't limit create, and pods are found by label.
        need(rule.get("resourceNames") or rule["verbs"] == ["create"] or (rule["resources"], rule["verbs"]) == (["pods"], ["list"])
             or rule["resources"] == ["endpointslices/restricted"], f"the provisioner may {rule['verbs']} any of {rule['resources']}")


def security(root):
    """Every pod of the applications runs under the restricted Pod Security standard."""
    for app, args in (("kuberoot", ()), ("kuberoot-handbook", ()), ("kuberoot-lab", ())):
        for o in render(root, app, *args):
            if o["kind"] != "Deployment":
                continue
            pod = o["spec"]["template"]["spec"]
            need(pod["securityContext"]["runAsNonRoot"] is True and pod["securityContext"]["seccompProfile"]["type"] == "RuntimeDefault",
                 f"{o['metadata']['name']}: the pod may run as root or without seccomp")
            for c in pod["containers"]:
                need(c["securityContext"]["allowPrivilegeEscalation"] is False and c["securityContext"]["capabilities"]["drop"] == ["ALL"],
                     f"{o['metadata']['name']}/{c['name']} keeps privileges")


def index(root):
    """The index entry has the eight fields and the version of the charts' image."""
    entry = load(root / INDEX)
    need(set(entry) == INDEX_FIELDS, f"fields {sorted(set(entry) ^ INDEX_FIELDS)}")
    need(re.fullmatch(r"v\d+\.\d+\.\d+", entry["version"]), f"version {entry['version']}")
    for app in SITES:
        image = load(root / APPS / app / "values.yaml")["image"]
        need(image.endswith(":" + entry["version"]), f"{app} uses {image}, the entry is {entry['version']}")


def guide(root):
    """INSTALL.md installs the versions in this tree, and names nobody's own tenant."""
    text = (root.parent / "INSTALL.md").read_text(encoding="utf-8")
    catalog = load(root / INDEX)["version"]
    need(set(re.findall(r"kuberoot/catalog:(\S+)", text)) == {catalog}, f"INSTALL.md does not connect the catalog {catalog}")
    charts = set(re.findall(r"charts/(kuberoot[a-z-]*) --version (\S+)", text))
    need(charts == {(app, catalog[1:]) for app in ("kuberoot", *SITES)}, f"INSTALL.md installs the charts {sorted(charts)}, the catalog is {catalog}")
    operator = load(root / APPS / "kubepkg/Chart.yaml")["appVersion"]
    need(set(re.findall(r"charts/kubepkg --version (\S+)", text)) == {operator}, f"INSTALL.md does not install the kubepkg {operator} of the catalog")
    tenants = set(re.findall(r"\btenant-[a-z0-9-]+", text)) - {"tenant-example"}
    need(not tenants, f"INSTALL.md names {sorted(tenants)}")
    need(not re.search(r"<version>|:latest\b", text), "INSTALL.md leaves a version to the reader")


def sites(root):
    """The handbook and the labs share their templates."""
    def templates(app):
        return {p.name: p.read_text(encoding="utf-8") for p in (root / APPS / app / "templates").iterdir()}
    need(templates(SITES[0]) == templates(SITES[1]), "the templates of the handbook and the lab differ")


def replace(path: str, old: str, new: str):
    """A mistake: one piece of a file is changed."""
    def mutate(root: pathlib.Path) -> None:
        file = root / path
        text = file.read_text(encoding="utf-8")
        if old not in text:
            sys.exit(f"the mistake can't be made: {path} has no {old!r}")
        file.write_text(text.replace(old, new, 1), encoding="utf-8")
    return mutate


CHECKS = {
    components: [
        replace(SOURCE, "path: apps/kuberoot-lab", "path: apps/lab"),
        replace(SOURCE, "        - name: kuberoot-lab\n          path: apps/kuberoot-lab\n", ""),
    ],
    definitions: [
        replace(f"{RD}/appdefs.yaml", "packageSource: kuberoot.apps", "packageSource: kuberoot.app"),
        replace(f"{APPS}/kuberoot/values.schema.json", '"maximum": 64', '"maximum": 40'),
        replace(f"{RD}/cozyrds/kuberoot-lab.yaml", "kind: KuberootLab", "kind: Lab"),
    ],
    visible: [
        replace(f"{RD}/cozyrds/kuberoot.yaml", "-admin-kubeconfig", "-kubeconfig"),
        replace(f"{APPS}/kuberoot-lab/templates/service.yaml", "name: {{ .Release.Name }}", "name: lab"),
    ],
    workbench: [
        replace(f"{APPS}/kuberoot-workbench/values.yaml", "artifactPrefix: kuberoot-apps-default", "artifactPrefix: kuberoot-default"),
        replace(f"{APPS}/kuberoot-workbench/templates/releases.yaml", '"component" "kuberoot-lab"', '"component" "lab"'),
        replace(f"{APPS}/kuberoot-workbench/templates/releases.yaml", '"storageClass" $v', '"storageclass" $v'),
    ],
    waiting: [
        replace(f"{RD}/cozyrds/kuberoot-workbench.yaml", "    waitStrategy: legacy\n", ""),
        replace(f"{RD}/cozyrds/kubepkg.yaml", "    waitStrategy: legacy\n", ""),
    ],
    schemas: [
        replace(f"{APPS}/kuberoot-lab/values.schema.json", '"type": "object",', '"type": "object", "additionalProperties": false,'),
        replace(f"{APPS}/kuberoot/values.yaml", "diskSize: 20Gi", "diskSize: 30Gi"),
        replace(f"{APPS}/kuberoot-handbook/values.yaml", "## @param {int} replicas", "## {int} replicas"),
    ],
    packages: [
        replace(f"{APPS}/kubepkg/values.yaml", "artifactPrefix: kuberoot-apps-default", "artifactPrefix: kuberoot-default"),
        replace(f"{APPS}/kubepkg/templates/release.yaml", "$v.imagePolicy | quote", "$v.imagePolicy"),
        replace(f"{APPS}/kubepkg/templates/release.yaml", "    replicas:", "    copies:"),
        replace(f"{APPS}/kubepkg/Chart.yaml", 'appVersion: "', 'appVersion: "0.'),
    ],
    distributions: [
        replace(f"{APPS}/kuberoot/files/distributions.yaml", "/router:v", "/edge:v"),
        replace(f"{APPS}/kuberoot/files/distributions.yaml", "/router:v0.", "/router:v9."),
        replace(f"{APPS}/kuberoot/files/distributions.yaml", "router: {", "gateway: {"),
        replace(f"{APPS}/kuberoot/values.yaml", "/provisioner:v0.", "/provisioner:v9."),
    ],
    limits: [
        replace(f"{APPS}/kuberoot/files/distributions.yaml", "maxNodes: 1", "maxNodes: 3"),
        replace(f"{APPS}/kuberoot/templates/_helpers.tpl", "and $v.storageClass (gt (int $v.nodes) 1)", "and $v.storageClass (gt (int $v.nodes) 9)"),
        replace(f"{APPS}/kuberoot/templates/_helpers.tpl", "(len .Release.Name) 50", "(len .Release.Name) 60"),
    ],
    secrets: [
        replace(f"{APPS}/kuberoot/templates/provisioner.yaml", "resources: [deployments], resourceNames: [{{ $name }}]", "resources: [deployments]"),
    ],
    security: [
        replace(f"{APPS}/kuberoot/templates/provisioner.yaml", "runAsNonRoot: true", "runAsNonRoot: false"),
    ],
    index: [
        replace(INDEX, "homepage:", "home:"),
        replace(INDEX, "version: v", "version: v1"),
    ],
    guide: [
        replace("../INSTALL.md", "kuberoot/catalog:v", "kuberoot/catalog:v1"),
        replace("../INSTALL.md", "charts/kuberoot-lab --version ", "charts/kuberoot-lab --version 1"),
        replace("../INSTALL.md", "charts/kubepkg --version ", "charts/kubepkg --version 1"),
        replace("../INSTALL.md", "tenant-example", "tenant-acme"),
    ],
    sites: [
        replace(f"{APPS}/kuberoot-lab/templates/nginx.yaml", "worker_processes 1", "worker_processes auto"),
    ],
}


def noticed(check, mutate) -> str:
    """What the check says about a broken copy; empty when it says nothing."""
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp) / "marketplace"
        shutil.copytree(MARKETPLACE, root, ignore=shutil.ignore_patterns("node_modules", "labs", "site"))
        shutil.copy(MARKETPLACE.parent / "INSTALL.md", root.parent)
        mutate(root)
        try:
            check(root)
        except Wrong as e:
            return str(e)
    return ""


def main() -> None:
    failed = 0
    for check, mistakes in CHECKS.items():
        try:
            check(MARKETPLACE)
            print(f"ok    {check.__doc__}")
        except Wrong as e:
            failed += 1
            print(f"FAIL  {check.__doc__}\n      {e}")
            continue
        for i, mutate in enumerate(mistakes if "--only-tree" not in sys.argv else (), 1):
            message = noticed(check, mutate)
            failed += not message
            print(f"      mistake {i}: " + (message.splitlines()[0][:150] if message else "NOT NOTICED"))
    if failed:
        sys.exit(f"{failed} problems")


if __name__ == "__main__":
    main()
