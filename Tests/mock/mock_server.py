#!/usr/bin/env python3
"""Stand-in for an SDS server, for trying the client without touching a real one.

  mock_server.py [--port 8350] [--tls CERT.pem] [--wds] [--log FILE]

Everything lives in memory. Accounts: admin / admin, reader / reader, nobody / nobody (no role).
"""
import argparse, copy, json, re, secrets, ssl, threading, time, urllib.parse
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ACCOUNTS = {"admin": ("admin", True, True), "reader": ("reader", False, True), "nobody": ("nobody", False, False)}
now = lambda: datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")
lock = threading.Condition(threading.RLock())
sessions, uploads, jobs, unattend, acls = {}, {}, [], {}, {}
state = {"token": 1, "changes": []}


def image(i, group, name, **more):
    return dict(id=i, groupName=group, fileName=f"install-({i}).wim", name=name, description=f"{name} for the office", architecture="amd64", productName="Microsoft Windows", version="10.0.26100.1",
                languages=["en-US"], defaultLanguage="en-US", totalBytes=16_123_456_789, hal="acpiapic", priority=500000, enabled=True, filters=[], hasUnattend=False, status="Ready", createdUtc=now(), modifiedUtc=now(), **more)


def package(i, name, cls, groups):
    return dict(id=f"pkg-{i}", displayName=name, infName=f"driver{i}.inf", folderName=f"driver{i}_amd64", provider="Contoso", className=cls, classGuid="{4d36e972-e325-11ce-bfc1-08002be10318}", version=f"1.0.{i}.0", driverDate="2025-06-01",
                architecture="amd64", signed=i % 3 != 0, bootCritical=cls == "SCSIAdapter", enabled=True, sizeBytes=1234567 * i, importedUtc=now(), catalogFile=f"driver{i}.cat", uncPath=f"\\\\SDS\\Drivers\\driver{i}", groups=groups,
                hardwareIds=[dict(hardwareId=f"PCI\\VEN_8086&DEV_{1000 + i}", description=name)])


db = {
    "image-groups": [dict(id=1, name="Windows 11", description="Clients"), dict(id=2, name="Windows Server", description="Servers"), dict(id=3, name="Ünïcode 组", description="")],
    "images": [image(1, "Windows 11", "Windows 11 Pro"), image(2, "Windows 11", "Windows 11 Enterprise"), image(3, "Windows Server", "Windows Server 2025")],
    "drivers": [package(i, n, c, g) for i, (n, c, g) in enumerate([("Contoso Ethernet", "Net", ["Latitude 7440"]), ("Contoso Storage", "SCSIAdapter", ["Latitude 7440"]), ("Contoso Audio", "MEDIA", []), ("Contoso Display", "Display", [])], 1)],
    "driver-groups": [dict(id=1, name="Latitude 7440", description="Laptops", enabled=True, applicability="Matching", filters=[dict(type="Model", policy="Include", values=["Latitude 7440"])], createdUtc=now()),
                      dict(id=2, name="Everything", enabled=False, applicability="All", filters=[], createdUtc=now())],
    "computers": [dict(id=i, name=f"PC-{i:03}", macAddress=f"00-15-5D-01-02-{i:02X}", smbiosGuid=None, architecture="amd64", description="", joinDomain=True, joinRights="JoinOnly", hasClientUnattend=False, origin=["Prestaged", "Approved", "ActiveDirectory"][i % 3],
                       directorySync=["InSync", "Failed", "NotApplicable"][i % 3], directoryError="Access is denied." if i % 3 == 1 else None, createdUtc=now(), modifiedUtc=now()) for i in range(1, 41)],
    "pending-devices": [dict(requestId=i, status="Pending" if i < 4 else "Rejected", macAddress=f"00-15-5D-0A-0B-{i:02X}", smbiosGuid="4c4c4544-0051-3510-8052-b4c04f4a31%02x" % i, architecture="amd64", ipAddress=f"192.168.0.{i}", firstSeenUtc=now(), lastSeenUtc=now()) for i in range(1, 6)],
    "multicast": [dict(id=1, name="Windows 11 Pro", installImageId=1, imageName="Windows 11 Pro", imageGroup="Windows 11", type="AutoCast", state="Active", createdUtc=now(), sessions=[], clients=[dict(id=1, macAddress="00-15-5D-01-02-01", ipAddress="192.168.0.1", computerName="PC-001", percentComplete=42.5, stream=0, joinedUtc=now())])],
}
logs = [dict(id=i, timestampUtc=now(), level=["Info", "Warning", "Error"][i % 3], message=f"Client message {i}", computerName=f"PC-{i:03}", macAddress=f"00-15-5D-01-02-{i:02X}", ipAddress=f"192.168.0.{i}", event="Install") for i in range(1, 30)]
settings = dict(responsePolicy="All", requireApprovalForUnknown=True, pendingPollIntervalSeconds=10, pendingMaxRetries=2160, pendingMessage="Wait for an administrator", pendingRecordRetentionDays=30, namingPolicy="%61Username%#", accountLocation="ServerDomain", joinDomain=True,
                defaultJoinRights="JoinOnly", clientLoggingEnabled=True, clientLoggingLevel="Info", multicastAddressStart="239.0.0.1", multicastAddressEnd="239.0.0.254", multicastPortStart=64001, multicastPortEnd=65000, multicastTransferMode="SingleSession",
                multicastSlowClientThresholdKbps=0, multicastFallbackToUnicast=True, multicastTimeToLive=32)
WDS = dict(settings=dict(answerClients=True, answerOnlyKnownClients=True, namingPolicy="WDS%#", multicastStart="239.1.0.1", multicastEnd="239.1.0.9", clientLogLevel=2), clientUnattend={"x64": "<unattend/>", "x64uefi": "<unattend/>", "ia64": "<unattend/>"},
           imageGroups=[dict(name="Legacy", bytes=5_000_000_000, acl=dict(inheritFromParent=True, entries=[]), images=[dict(id="img1", group="Legacy", fileName="install.wim", name="Windows 10", architecture="x64", enabled=True, priority=5, filters=[dict(type="Uuid", policy="Include", values=["4C4C4544-0051-3510-8052-B4C04F4A3132"])]),
                                                                                                                  dict(id="img2", group="Legacy", fileName="install-(2).wim", name="Windows 10 N", architecture="x64", enabled=False, priority=6, hasUnattend=True, filters=[])]),
                        dict(name="Windows 11", bytes=1000, images=[dict(id="img3", fileName="w.wim", name="Dup", architecture="x64", enabled=True, filters=[])])],
           bootImages=[dict(name="Boot x64", fileName="boot.wim", architecture="x64", priority=1, enabled=True, size=500_000_000)], driverGroups=[dict(name="WDS group", enabled=True, applicability="Matched", packageIds=["1"], filters=[dict(type="InstallImage", policy="Include", values=["img1"]), dict(type="Nothing", policy="Include", values=["x"])])],
           driverPackages=[dict(id="1", name="WDS NIC", infPath="C:\\RemoteInstall\\nic.inf", enabled=True, architecture="x64", className="Net", provider="Fabrikam", version="2.0", groups=["WDS group"])],
           clients=[dict(deviceId="{00000000-0000-0000-0000-00155D0A0B0C}".replace("00000000-0000-0000-0000-", ""), name="OLD-1", joinDomain=True), dict(deviceId="1234", name="OLD-2")], transmissions=[dict(name="Cast", imageGroup="Legacy", fileName="install.wim", type="AutoCast")], warnings=["One boot image could not be read."])


class Problem(Exception):
    def __init__(self, status, detail, errors=None):
        self.status, self.body = status, dict(title="Error", status=status, detail=detail, **({"errors": errors} if errors else {}))


def changed(topic):
    with lock:
        state["token"] += 1
        state["changes"].append((state["token"], topic))
        lock.notify_all()


def find(kind, key, value):
    for item in db[kind]:
        if str(item[key]).lower() == str(value).lower():
            return item
    raise Problem(404, f"There is no {value}.")


def next_id(kind): return max([i["id"] for i in db[kind]] or [0]) + 1


def add_job(kind, description, work, seconds=2.0):
    job = dict(id=secrets.token_hex(6), type=kind, description=description, status="Queued", progress=0, requestedBy="SDS\\admin", createdUtc=now())
    jobs.insert(0, job)

    def run():
        job.update(status="Running", startedUtc=now(), stage="Working")
        for p in range(0, 100, 20):
            job["progress"] = p
            changed("jobs")
            time.sleep(seconds / 5)
        try:
            result = work()
            job.update(status="Succeeded", progress=100, resultJson=json.dumps(result) if result is not None else None)
        except Exception as e:
            job.update(status="Failed", error=str(e))
        job.update(completedUtc=now(), stage=None)
        changed("jobs")
    threading.Thread(target=run, daemon=True).start()
    return job


ROUTES = []


def route(method, pattern, admin=True):
    def add(fn):
        ROUTES.append((method, re.compile("^/api/" + re.sub(r"\{(\w+)\}", r"(?P<\1>[^/]+)", pattern) + "$"), fn, admin))
        return fn
    return add


def reader(pattern): return route("GET", pattern, False)


def groups_view():
    for g in db["image-groups"]:
        g.update(imageCount=sum(i["groupName"] == g["name"] for i in db["images"]), resourceFileBytes=4_200_000_000, uncPath=f"\\\\SDS\\Images\\{g['name']}")
        g.setdefault("createdUtc", now())
        g.setdefault("modifiedUtc", now())
    return db["image-groups"]


def driver_groups_view():
    for g in db["driver-groups"]:
        g["packageCount"] = sum(g["name"] in p["groups"] for p in db["drivers"])
    return db["driver-groups"]


@reader("image-groups")
def _(r): return groups_view()
@route("POST", "image-groups")
def _(r):
    if any(g["name"].lower() == (r.body.get("name") or "").lower() for g in db["image-groups"]): raise Problem(409, "The group already exists.")
    if not r.body.get("name"): raise Problem(400, "Not valid.", {"name": ["A name is required."]})
    g = dict(id=next_id("image-groups"), name=r.body["name"], description=r.body.get("description"))
    db["image-groups"].append(g)
    changed("imageGroups")
    return groups_view()[-1]
@route("PATCH", "image-groups/{name}")
def _(r, name):
    g = find("image-groups", "name", name)
    if r.body.get("name"):
        for i in db["images"]:
            if i["groupName"] == g["name"]: i["groupName"] = r.body["name"]
        g["name"] = r.body["name"]
    g["description"] = r.body.get("description")
    changed("imageGroups")
    return g
@route("DELETE", "image-groups/{name}")
def _(r, name):
    g = find("image-groups", "name", name)
    inside = [i for i in db["images"] if i["groupName"] == g["name"]]
    if inside and r.query.get("force") != "true": raise Problem(409, f"The group {g['name']} has {len(inside)} image(s).")
    for i in inside: db["images"].remove(i)
    db["image-groups"].remove(g)
    changed("imageGroups")
@route("POST", "image-groups/{name}/compact")
def _(r, name): return add_job("CompactGroup", f"Compact {name}", lambda: dict(group=name, bytesReclaimed=123456789, resourceFileBytes=1000))
@route("POST", "image-groups/{name}/images")
def _(r, name):
    find("image-groups", "name", name)
    if r.query.get("uploadId") not in uploads and not r.body.get("sourcePath"): raise Problem(400, "No source.")

    def work():
        for n in r.body["indexes"]:
            i = next_id("images")
            db["images"].append(image(i, name, r.body.get("name") or f"New image {n}"))
            db["images"][-1].update(enabled=r.body["enabled"], priority=r.body.get("priority") or 500000, hasUnattend=bool(r.body.get("unattendXml")))
        changed("imageGroups")
        return dict(added=len(r.body["indexes"]))
    return add_job("AddImage", f"Add images to {name}", work)


ACL = lambda: dict(inheritFromParent=True, entries=[dict(identity="BUILTIN\\Administrators", access="FullControl", allow=True, inherited=True), dict(identity="SDS\\Technicians", access="Read", allow=True, inherited=False)])
for kind in ("image-groups", "images"):
    @reader(kind + "/{key}/acl")
    def _(r, key, kind=kind): return acls.setdefault(kind + key, ACL())
    @route("PUT", kind + "/{key}/acl")
    def _(r, key, kind=kind):
        acls[kind + key] = dict(inheritFromParent=r.body["inheritFromParent"], entries=[e for e in ACL()["entries"] if e["inherited"]] + [dict(e, inherited=False) for e in r.body["entries"]])
        return acls[kind + key]


@reader("images")
def _(r): return [i for i in db["images"] if r.query.get("group", i["groupName"]) == i["groupName"]]
@route("POST", "images/inspect")
def _(r):
    if r.query.get("uploadId") not in uploads: raise Problem(400, "The file is not a WIM file.")
    return [dict(index=n, name=f"Image {n} of the file", description="From the file", architecture="amd64", version="10.0.1", languages=["en-US", "de-DE"], totalBytes=n * 5_000_000_000) for n in (1, 2, 3)]
@route("PATCH", "images/{id}")
def _(r, id):
    i = find("images", "id", id)
    i.update({k: v for k, v in r.body.items() if v is not None})
    changed("images")
    return i
@route("DELETE", "images/{id}")
def _(r, id):
    db["images"].remove(find("images", "id", id))
    changed("images")
@route("POST", "images/{id}/export")
def _(r, id):
    i = find("images", "id", id)
    return add_job("ExportImage", f"Export {i['name']}", lambda: dict(path=r.body.get("destinationPath") or "C:\\staging\\x.wim", bytes=9, index=1, name=i["name"], staged=not r.body.get("destinationPath")))
for verb in ("copy", "move"):
    @route("POST", "images/{id}/" + verb)
    def _(r, id, verb=verb):
        i = find("images", "id", id)
        target = find("image-groups", "name", r.body.get("targetGroup"))["name"]

        def work():
            if verb == "move": i["groupName"] = target
            else: db["images"].append(dict(i, id=next_id("images"), groupName=target, name=r.body.get("name") or i["name"]))
            changed("images")
        return add_job("CopyImage", f"{verb} {i['name']}", work)
@route("POST", "images/{id}/replace")
def _(r, id): return add_job("ReplaceImage", f"Replace {id}", lambda: dict(name="x"))
@reader("images/{id}/filters")
def _(r, id): return find("images", "id", id)["filters"]
@route("PUT", "images/{id}/filters")
def _(r, id):
    find("images", "id", id)["filters"] = r.body
    changed("images")
    return r.body


for kind, flag in (("images", "hasUnattend"), ("computers", "hasClientUnattend"), ("server/client-unattend", None)):
    pattern = kind + ("/{key}/unattend" if flag else "/{key}")
    @reader(pattern)
    def _(r, key, kind=kind):
        if kind + key not in unattend: raise Problem(404, "There is no unattend file.")
        return unattend[kind + key].encode()
    @route("PUT", pattern)
    def _(r, key, kind=kind, flag=flag):
        unattend[kind + key] = r.raw.decode()
        if flag: find(kind, "id", key)[flag] = True
    @route("DELETE", pattern)
    def _(r, key, kind=kind, flag=flag):
        unattend.pop(kind + key, None)
        if flag: find(kind, "id", key)[flag] = False


@reader("drivers")
def _(r): return db["drivers"]
@route("POST", "drivers/import")
def _(r):
    names = r.body["driverGroups"]
    for n in names: find("driver-groups", "name", n)

    def work():
        n = len(db["drivers"]) + 1
        db["drivers"].append(package(n, f"Imported driver {n}", "Net", list(names)))
        changed("drivers")
        return dict(imported=db["drivers"][-1:], duplicates=[], skipped=[dict(inf="C:\\x\\old.inf", reason="No supported architecture")])
    return add_job("ImportDrivers", "Import drivers", work)
@reader("drivers/{id}")
def _(r, id): return find("drivers", "id", id)
@route("PATCH", "drivers/{id}")
def _(r, id):
    find("drivers", "id", id).update({k: v for k, v in r.body.items() if v is not None})
    changed("drivers")
    return find("drivers", "id", id)
@route("DELETE", "drivers/{id}")
def _(r, id):
    db["drivers"].remove(find("drivers", "id", id))
    changed("drivers")


@reader("driver-groups")
def _(r): return driver_groups_view()
@route("POST", "driver-groups")
def _(r):
    if not r.body.get("name"): raise Problem(400, "Not valid.", {"name": ["A name is required."]})
    if any(g["name"].lower() == r.body["name"].lower() for g in db["driver-groups"]): raise Problem(409, "The group already exists.")
    db["driver-groups"].append(dict(r.body, id=next_id("driver-groups"), createdUtc=now()))
    changed("driverGroups")
    return driver_groups_view()[-1]
@route("PUT", "driver-groups/{name}")
def _(r, name):
    g = find("driver-groups", "name", name)
    for p in db["drivers"]: p["groups"] = [r.body["name"] if n == g["name"] else n for n in p["groups"]]
    g.update(r.body)
    changed("driverGroups")
    return g
@route("DELETE", "driver-groups/{name}")
def _(r, name):
    g = find("driver-groups", "name", name)
    db["driver-groups"].remove(g)
    for p in db["drivers"]: p["groups"] = [n for n in p["groups"] if n != g["name"]]
    changed("driverGroups")
@reader("driver-groups/{name}/packages")
def _(r, name): return [p for p in db["drivers"] if find("driver-groups", "name", name)["name"] in p["groups"]]
for end, present in (("", True), ("/remove", False)):
    @route("POST", "driver-groups/{name}/packages" + end)
    def _(r, name, present=present):
        g = find("driver-groups", "name", name)
        for id in r.body["packageIds"]:
            p = find("drivers", "id", id)
            p["groups"] = [n for n in p["groups"] if n != g["name"]] + ([g["name"]] if present else [])
        changed("driverGroups")
        return driver_groups_view() and g


@reader("computers")
def _(r): return [c for c in db["computers"] if r.query.get("search", "").lower() in json.dumps(c).lower()]
def computer(body, c):
    if not body.get("name"): raise Problem(400, "Not valid.", {"name": ["A name is required."]})
    c.update({k: v for k, v in body.items() if k != "clientUnattend"}, hasClientUnattend=bool(body.get("clientUnattend")), modifiedUtc=now())
    if body.get("clientUnattend"): unattend["computers" + str(c["id"])] = body["clientUnattend"]
    changed("computers")
    return c
@route("POST", "computers")
def _(r):
    c = dict(id=next_id("computers"), origin="Prestaged", directorySync="InSync", createdUtc=now())
    computer(r.body, c)
    db["computers"].append(c)
    return c
@route("PUT", "computers/{id}")
def _(r, id): return computer(r.body, find("computers", "id", id))
@route("DELETE", "computers/{id}")
def _(r, id):
    db["computers"].remove(find("computers", "id", id))
    changed("computers")
@route("POST", "computers/{id}/sync")
def _(r, id):
    c = find("computers", "id", id)
    c.update(directorySync="InSync", directoryError=None)
    changed("computers")
    return c


@reader("pending-devices")
def _(r): return [d for d in db["pending-devices"] if r.query.get("status", d["status"]) == d["status"]]
def decide(d, status, body):
    if d["status"] != "Pending": raise Problem(409, f"Request {d['requestId']} was already decided.")
    d.update(status=status, decidedUtc=now(), decidedBy="SDS\\admin", message=body.get("message"))
    changed("pendingDevices")
    return d
@route("POST", "pending-devices/approve-all")
def _(r): return [decide(d, "Approved", r.body) for d in db["pending-devices"] if d["status"] == "Pending"]
@route("POST", "pending-devices/{id}/approve")
def _(r, id): return decide(find("pending-devices", "requestId", id), "Approved", r.body)
@route("POST", "pending-devices/{id}/reject")
def _(r, id): return decide(find("pending-devices", "requestId", id), "Rejected", r.body)
@route("DELETE", "pending-devices")
def _(r):
    gone = [d for d in db["pending-devices"] if r.query.get("status", d["status"]) == d["status"]]
    for d in gone: db["pending-devices"].remove(d)
    changed("pendingDevices")
    return dict(deleted=len(gone))
@route("DELETE", "pending-devices/{id}")
def _(r, id):
    db["pending-devices"].remove(find("pending-devices", "requestId", id))
    changed("pendingDevices")


@reader("client-logs")
def _(r): return [l for l in logs if r.query.get("minimumLevel", "Info") in ("Info", l["level"])]
@reader("multicast")
def _(r): return db["multicast"]
@route("POST", "multicast")
def _(r):
    i = find("images", "id", r.body["installImageId"])
    db["multicast"].append(dict(r.body, id=next_id("multicast"), imageName=i["name"], imageGroup=i["groupName"], state="Waiting", sessions=[], clients=[], createdUtc=now()))
    changed("multicast")
    return db["multicast"][-1]
@reader("multicast/{id}")
def _(r, id): return find("multicast", "id", id)
for verb, status in (("start", "Active"), ("stop", "Stopped")):
    @route("POST", "multicast/{id}/" + verb)
    def _(r, id, status=status):
        find("multicast", "id", id)["state"] = status
        changed("multicast")
        return find("multicast", "id", id)
@route("DELETE", "multicast/{id}/clients/{client}")
def _(r, id, client):
    t = find("multicast", "id", id)
    t["clients"].remove(next(c for c in t["clients"] if str(c["id"]) == client))
    changed("multicast")
@route("DELETE", "multicast/{id}")
def _(r, id):
    db["multicast"].remove(find("multicast", "id", id))
    changed("multicast")


@reader("jobs")
def _(r): return jobs[:int(r.query.get("take", 50))]
@reader("jobs/{id}")
def _(r, id):
    for j in jobs:
        if j["id"] == id: return j
    raise Problem(404, "There is no such job.")
@reader("jobs/{id}/file")
def _(r, id): return b"MSWIM\0\0\0 exported"
@route("DELETE", "uploads/{id}")
def _(r, id):
    if not uploads.pop(id, None): raise Problem(404, "There is no such upload.")


@reader("server")
def _(r):
    share = lambda n: f"\\\\mock-sds.contoso.test\\{n}"
    return dict(server="mock-sds.contoso.test", version="1.0.0-mock", root="D:\\SDSREMINST", shares=dict(images=share("images"), drivers=share("drivers")), folders=dict(pxeCore="D:\\SDSREMINST\\PXECORE", images="D:\\SDSREMINST\\IMAGES", drivers="D:\\SDSREMINST\\DRIVERS"),
                dataDirectory="C:\\ProgramData\\SDS", activeDirectory=True, counts=dict(imageGroups=len(db["image-groups"]), images=len(db["images"]), driverPackages=len(db["drivers"]), driverGroups=len(db["driver-groups"]), computers=len(db["computers"]),
                pendingDevices=sum(d["status"] == "Pending" for d in db["pending-devices"]), multicastTransmissions=len(db["multicast"])))
@reader("server/settings")
def _(r): return settings
@route("PUT", "server/settings")
def _(r):
    settings.update(r.body)
    changed("settings")
    return settings
@route("POST", "server/reconcile")
def _(r): return dict(groupsImported=[], groupsRecreated=[], imagesImported=["Windows 11\\install.wim"], imagesMissing=[], imagesRestored=[], driversImported=[], driversMissing=[], driverFoldersIgnored=["old"], errors=[])
@reader("server/wds")
def _(r): return dict(installed=options.wds, running=options.wds)
@route("GET", "server/wds/inventory")
def _(r): return WDS
@route("POST", "server/wds/image-groups/{name}/copy")
def _(r, name):
    def work():
        db["image-groups"].append(dict(id=next_id("image-groups"), name=name))
        for f in r.body["images"]:
            db["images"].append(image(next_id("images"), name, f))
            db["images"][-1]["fileName"] = f
        changed("imageGroups")
        return dict(group=name, images=len(r.body["images"]), bytes=1, warnings=["A warning of the copy."])
    return add_job("CopyWdsImageGroup", f"Copy {name}", work)
@route("POST", "server/wds/boot-image")
def _(r): return add_job("CopyWdsBootImage", "Copy the boot image", lambda: None)
@route("POST", "server/wds/stop")
def _(r): return dict(pxeServerRestarted=True)
@reader("changes")
def _(r):
    since, end = r.query.get("since"), time.time() + float(r.query.get("wait", 0))
    with lock:
        while since and since == str(state["token"]) and time.time() < end: lock.wait(max(0.01, end - time.time()))
        topics = sorted({t for n, t in state["changes"] if since and since.isdigit() and n > int(since)})
        return dict(token=str(state["token"]), all=False, changed=topics)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args): pass

    def answer(self, status, body=None, headers=()):
        kind = "application/json"
        if isinstance(body, bytes): data, kind = body, "application/octet-stream"
        elif body is None: data = b""
        else:
            clean = lambda v: {k: clean(x) for k, x in v.items() if x is not None} if isinstance(v, dict) else [clean(x) for x in v] if isinstance(v, list) else v
            data = json.dumps(clean(body)).encode()
        self.send_response(status)
        for h in headers: self.send_header(*h)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_one(self):
        url = urllib.parse.urlsplit(self.path)
        path, self.query = url.path, dict(urllib.parse.parse_qsl(url.query))
        if self.headers.get("Transfer-Encoding") == "chunked":
            self.raw = b""
            while n := int(self.rfile.readline(), 16): self.raw += self.rfile.read(n); self.rfile.readline()
            self.rfile.readline()
        else: self.raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if options.log and not path.startswith("/api/changes"):
            with open(options.log, "a") as f: f.write(f"{self.command} {self.path} {'' if path == '/api/auth/login' else self.raw[:600].decode('utf-8', 'replace')}\n")
        if path == "/api/auth/login":
            self.body = json.loads(self.raw)
            account = ACCOUNTS.get(self.body.get("userName", "").lower())
            if not account or account[0] != self.body.get("password"): raise Problem(401, "Wrong user name or password.")
            token = secrets.token_hex(16)
            sessions[token] = self.body["userName"].lower()
            return self.answer(200, dict(name="SDS\\" + sessions[token]), [("Set-Cookie", f"sds.session={token}; path=/; httponly")])
        token = re.search(r"sds\.session=(\w+)", self.headers.get("Cookie") or "")
        user = sessions.get(token[1]) if token else None
        if not user: return self.answer(401, dict(title="Unauthorized", status=401), [("WWW-Authenticate", "Negotiate")])
        _, is_admin, is_reader = ACCOUNTS[user]
        if self.command != "GET" and self.headers.get("X-SDS-Request") != "1": raise Problem(400, "The header X-SDS-Request is missing.")
        if path == "/api/auth/me": return self.answer(200, dict(name="SDS\\" + user, isAdmin=is_admin, isReader=is_reader))
        if path == "/api/auth/logout":
            sessions.pop(token[1])
            return self.answer(204)
        if path == "/api/uploads" and self.command == "POST":
            id = secrets.token_hex(8)
            uploads[id] = len(self.raw)
            return self.answer(200, dict(uploadId=id, fileName=self.query.get("fileName"), bytes=len(self.raw)))
        self.body = json.loads(self.raw) if self.raw and "json" in (self.headers.get("Content-Type") or "") else {}
        for method, pattern, fn, admin in ROUTES:
            if (m := pattern.match(path)) and method == self.command:
                if admin and not is_admin or not is_reader: raise Problem(403, "This needs another role.")
                result = fn(copy.copy(self), **{k: urllib.parse.unquote(v) for k, v in m.groupdict().items()})  # jobs read it later
                return self.answer(204 if result is None else 200, result)
        raise Problem(404 if not any(p.match(path) for _, p, _, _ in ROUTES) else 405, f"No route: {self.command} {path}")

    def do_GET(self):
        try: self.handle_one()
        except Problem as p: self.answer(p.status, p.body)
        except (BrokenPipeError, ConnectionResetError): pass
        except Exception as e:
            import traceback
            traceback.print_exc()
            self.answer(500, dict(title="Mock failure", status=500, detail=repr(e)))
    do_POST = do_PUT = do_PATCH = do_DELETE = do_GET


parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
parser.add_argument("--port", type=int, default=8350)
parser.add_argument("--tls", help="PEM file with a certificate and its key")
parser.add_argument("--wds", action="store_true", help="there is a WDS server to migrate from")
parser.add_argument("--log", help="file that gets every request, without passwords")
options = parser.parse_args()
server = ThreadingHTTPServer(("127.0.0.1", options.port), Handler)
server.daemon_threads = True
if options.tls:
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(options.tls)
    server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
print("listening on", options.port, flush=True)
server.serve_forever()
