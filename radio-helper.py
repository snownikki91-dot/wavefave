#!/usr/bin/env python3
"""Локальный помощник пульта радио: окно <-> iPad."""
import base64
import json
import queue
import re
import threading
import time
import urllib.request
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, quote, urlparse

try:
    import pexpect
except Exception:
    pexpect = None

HOST = "127.0.0.1"
PORT = 49376
IPAD = "192.168.1.188"
OUT = "/var/mobile/Applications/F1252D98-4173-48B9-B662-84E351AD4C05/Documents/cy-out.txt"
SCRIPT = "/tmp/pult-helper.cy"

STATUS = """(function(){try{var apc=choose(AudioPlayerController)[0];var st=apc?(*apc)._audioStream:null;var id="",name="";if(st){var el=(*st)._outlineElement;var d=el?(*el)._attributeDictionary:null;if(d){id=String([d objectForKey:@"guide_id"]);name=String([d objectForKey:@"text"]);}}var inf=[[MPNowPlayingInfoCenter defaultCenter] nowPlayingInfo];var tr="";if(inf){var a=String([inf objectForKey:@"artist"]);var t=String([inf objectForKey:@"title"]);tr=(a&&a!="null"?a+" — ":"")+(t&&t!="null"?t:"");}var ac=choose(AudioControlsView)[0];var playing=ac?([(*ac)._pauseButton isHidden]?false:true):false;var vs=choose(MPVolumeSlider)[0];var vol=vs?Math.round([vs value]*100):0;var buf=false;var pct=0;var stt="";var foot=choose(NowPlayingInfoFooterView);for(var fi=0;fi<[foot count];fi++){var f=[foot objectAtIndex:fi];var ai=(*f)._activityIndicatorView;if(ai&&![ai isHidden]&&[ai isAnimating]){buf=true;}var pv=(*f)._progressView;if(pv){try{var raw=(*pv).availableBufferPecentage;if(typeof raw==="number"&&isFinite(raw)){var p=Math.round(raw*100);if(p>pct&&p<=100){pct=p;}}}catch(e){}}var sl=(*f)._statusLabel;if(sl&&![sl isHidden]){var sx=String([sl text]);if(sx&&sx!="null"&&sx!=""){var mm=sx.match(/([0-9]+)\s*%/);if(mm){var q=parseInt(mm[1],10);if(q>pct&&q<=100){pct=q;}}else if(sx.indexOf("уфер")<0&&sx.indexOf("UFFER")<0){stt=sx;}}}}return JSON.stringify({connected:true,playing:playing,station:name,stationId:id,track:tr,volume:vol,buffering:buf,bufferPercent:pct,statusText:stt});}catch(e){return JSON.stringify({connected:false,playing:false,station:"Нет связи",stationId:"",track:"",volume:0,buffering:false,statusText:""});}})()"""
STATUS_BODY = STATUS.removeprefix("(function(){").removesuffix("})()")

STATIONS = """(function(){
try {
  var tabs = choose(UITableView);
  var out = [];
  for (var ti = 0; ti < [tabs count]; ti++) {
    var t = [tabs objectAtIndex:ti];
    var ds = null;
    try { ds = [t dataSource]; } catch (e) { }
    var inner = ds ? (*ds)._dataSource : null;
    if (inner && String([inner class]) === "OPMLSectionDataSource") {
      var sec = (*inner)._sections;
      for (var s = 0; s < [sec count]; s++) {
        var ar = (*[sec objectAtIndex:s])._referenceArray;
        if (ar && [ar isKindOfClass:[NSArray class]]) {
          var c = [ar count];
          for (var r = 0; r < c; r++) {
            var d = (*[ar objectAtIndex:r])._attributeDictionary;
            var id = d ? String([d objectForKey:@"guide_id"]) : "";
            if (id && id.charAt(0) === "s") {
              var nm = String([d objectForKey:@"text"]);
              var img = d ? String([d objectForKey:@"image"]) : "";
              if (img === "null") { img = ""; }
              if (nm && !(nm === "null")) { out.push({id:id, name:nm, image:img}); }
            }
          }
        }
      }
    }
  }
  var seen = {};
  var uniq = [];
  for (var i = 0; i < out.length; i++) {
    if (!seen[out[i].id]) { seen[out[i].id] = 1; uniq.push(out[i]); }
  }
  return JSON.stringify(uniq);
} catch (e) { return "[]"; }
})()"""

FAVORITES = """(function(){
try {
  var fvc = [choose(FavoritesViewController) objectAtIndex:0];
  if (!fvc) { return "[]"; }
  var tc = (*fvc)._tableController;
  var ds = tc ? (*tc)._dataSource : null;
  var inner = ds ? (*ds)._dataSource : null;
  if (!inner || String([inner class]) !== "OPMLSectionDataSource") { return "[]"; }
  var sec = (*inner)._sections;
  var out = [];
  for (var s = 0; s < [sec count]; s++) {
    var se = [sec objectAtIndex:s];
    var cont = se ? (*se)._containerOutlineElement : null;
    var ch = cont ? (*cont)._children : null;
    if (!ch) { continue; }
    for (var r = 0; r < [ch count]; r++) {
      var d = (*[ch objectAtIndex:r])._attributeDictionary;
      var id = d ? String([d objectForKey:@"guide_id"]) : "";
      if (id && id.charAt(0) === "s") {
        var nm = String([d objectForKey:@"text"]);
        var img = d ? String([d objectForKey:@"image"]) : "";
        if (img === "null") { img = ""; }
        if (nm && !(nm === "null")) { out.push({id:id, name:nm, image:img}); }
      }
    }
  }
  return JSON.stringify(out);
} catch (e) { return "[]"; }
})()"""

SIMILAR = """(function(){
try {
  var tabs = choose(UITableView);
  for (var ti = 0; ti < [tabs count]; ti++) {
    var t = [tabs objectAtIndex:ti];
    var ds = null;
    try { ds = [t dataSource]; } catch (e) { }
    var inner = ds ? (*ds)._dataSource : null;
    if (!inner || String([inner class]) !== "OPMLSectionDataSource") { continue; }
    var sec = (*inner)._sections;
    for (var s = 0; s < [sec count]; s++) {
      var se = [sec objectAtIndex:s];
      var cont = se ? (*se)._containerOutlineElement : null;
      var title = cont ? String([cont text]) : "";
      if (title !== "You may also like") { continue; }
      var ch = (*cont)._children;
      var out = [];
      for (var r = 0; r < [ch count]; r++) {
        var d = (*[ch objectAtIndex:r])._attributeDictionary;
        var id = d ? String([d objectForKey:@"guide_id"]) : "";
        if (id && id.charAt(0) === "s") {
          var nm = String([d objectForKey:@"text"]);
          var img = d ? String([d objectForKey:@"image"]) : "";
          if (img === "null") { img = ""; }
          if (nm && !(nm === "null")) { out.push({id:id, name:nm, image:img}); }
        }
      }
      return JSON.stringify(out);
    }
  }
  return "[]";
} catch (e) { return "[]"; }
})()"""

PLAY_ID = """(function(){
try {
  var tabs = choose(UITableView);
  for (var ti = 0; ti < [tabs count]; ti++) {
    var t = [tabs objectAtIndex:ti];
    var ds = null;
    try { ds = [t dataSource]; } catch (e) { }
    var inner = ds ? (*ds)._dataSource : null;
    if (inner && String([inner class]) === "OPMLSectionDataSource") {
      var sec = (*inner)._sections;
      for (var s = 0; s < [sec count]; s++) {
        var ar = (*[sec objectAtIndex:s])._referenceArray;
        if (ar && [ar isKindOfClass:[NSArray class]]) {
          var c = [ar count];
          for (var r = 0; r < c; r++) {
            var d = (*[ar objectAtIndex:r])._attributeDictionary;
            var id = d ? String([d objectForKey:@"guide_id"]) : "";
            if (id === "%s") {
              [[t delegate] tableView:t didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:s]];
              return "OK";
            }
          }
        }
      }
    }
  }
  return "СТАНЦИЯ НЕ НАЙДЕНА";
} catch (e) { return "Не удалось выбрать станцию"; }
})()"""

SEARCH_PLAY = """(function(){
try {
  var query = "%s";
  var wanted = "%s";
  var bs = choose(CenteredButton);
  for (var k = 0; k < [bs count]; k++) {
    if ([[bs objectAtIndex:k] tag] == 5) { [[bs objectAtIndex:k] sendActionsForControlEvents:64]; break; }
  }
  var sb = [choose(UISearchBar) objectAtIndex:0];
  if (!sb) { return "НЕТ ПОЛЯ ПОИСКА"; }
  [sb setText:query];
  [[sb delegate] searchBar:sb textDidChange:query];
  [NSThread sleepForTimeInterval:1.2];
  var tables = choose(UISearchResultsTableView);
  for (var t = 0; t < [tables count]; t++) {
    var table = [tables objectAtIndex:t];
    var ds = [table dataSource];
    var inner = ds ? (*ds)._dataSource : null;
    var sec = inner ? (*inner)._sections : null;
    if (!sec) { continue; }
    for (var s = 0; s < [sec count]; s++) {
      var ar = (*[sec objectAtIndex:s])._referenceArray;
      if (!ar) { continue; }
      for (var r = 0; r < [ar count]; r++) {
        var d = (*[ar objectAtIndex:r])._attributeDictionary;
        var id = d ? String([d objectForKey:@"guide_id"]) : "";
        if (id === wanted) {
          [[table delegate] tableView:table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:s]];
          return "OK";
        }
      }
    }
  }
  return "СТАНЦИЯ НЕ НАЙДЕНА";
} catch (e) { return "Не удалось выбрать станцию"; }
})()"""

BUTTON = """(function(){var ac=choose(AudioControlsView)[0];var b=ac?(*ac)._%s:null;if(!b)return "НЕТ КНОПКИ";[b sendActionsForControlEvents:64];return "OK";})()"""

FAVORITE = """(function(){var v=choose(NowPlayingInfoFooterView)[0];if(!v)return "НЕТ КНОПКИ";[v didTouchFavoriteButton:nil];return "OK";})()"""

VOLUME = """(function(){var val=%s;try{var av=[objc_getClass("AVSystemController") sharedAVSystemController];if(av){[av setVolumeTo:val forCategory:@"Audio/Video"];}}catch(e){}var v=choose(MPVolumeSlider)[0];if(v){[v setValue:val animated:NO];[v sendActionsForControlEvents:64];}return "OK";})()"""

ARTWORK = """(function(){
try {
  var id = "";
  var apc = choose(AudioPlayerController)[0];
  var st = apc ? (*apc)._audioStream : null;
  var el = st ? (*st)._outlineElement : null;
  var d = el ? (*el)._attributeDictionary : null;
  if (d) { id = String([d objectForKey:@"guide_id"]); if (id === "null") { id = ""; } }
  var img = null;
  var inf = [[MPNowPlayingInfoCenter defaultCenter] nowPlayingInfo];
  var art = inf ? [inf objectForKey:@"artwork"] : null;
  if (art) {
    var inner = (*art)._internal;
    if (inner) { img = [inner objectForKey:@"image"]; }
  }
  var data = img ? UIImageJPEGRepresentation(img, 0.72) : null;
  if (data) { return JSON.stringify({id:id, data:[data base64Encoding]}); }
} catch (e) { }
return JSON.stringify({id:"", data:""});
})()"""

ANSI = re.compile(r"\x1b\[[0-9;?]*[a-zA-Z]")
PID_COMMAND = (
    "PID=$(/bin/ps -ax | /bin/grep -i 'TuneIn Radio Pro.app' | "
    "/bin/grep -v grep | /bin/sed 's/^ *//' | /bin/sed 's/ .*//')"
)


CYCRIPT_LOCK = threading.Lock()

class Bridge:
    """Один постоянный сеанс SSH; команды Cycript идут через файл сценария."""

    def __init__(self):
        self.lock = threading.Lock()
        self.child = None
        self.password = ""
        try:
            access = Path.home() / "Documents/Проект по умолчанию/agent-channel/access-for-vinni.md"
            if access.exists():
                m = re.search(r"Пароль:\s*`?([^\s`]+)", access.read_text(encoding="utf-8", errors="replace"))
                if m:
                    self.password = m.group(1)
        except Exception:
            self.password = ""

    def _drop(self):
        if self.child:
            try:
                self.child.terminate(force=True)
            except Exception:
                pass
            self.child = None

    def connect(self):
        if self.child and self.child.isalive():
            return
        self._drop()
        self.child = pexpect.spawn(
            "/usr/bin/ssh",
            [
                "-tt", "-oStrictHostKeyChecking=no", "-oUserKnownHostsFile=/dev/null",
                "-oHostKeyAlgorithms=+ssh-rsa", "-oPubkeyAcceptedAlgorithms=+ssh-rsa",
                f"root@{IPAD}",
            ],
            timeout=30,
            encoding="utf-8",
            codec_errors="replace",
            dimensions=(40, 200),
        )
        self.child.delaybeforesend = 0.01
        self.child.expect("(?i)password:")
        self.child.sendline(self.password)
        self.child.expect(r"# $", timeout=20)
        self.child.sendline("stty -echo")
        self.child.expect(r"# $", timeout=10)

    @staticmethod
    def _clean(text):
        return ANSI.sub("", text).replace("\r", "")

    def run(self, expr, timeout=10):
        with self.lock:
            try:
                self.connect()
                script = (
                    'var app = @"' + OUT + '";\n'
                    "var result = " + expr + ";\n"
                    "[result writeToFile:app atomically:YES encoding:4 error:nil];\n"
                )
                encoded = base64.b64encode(script.encode("utf-8")).decode("ascii")
                self.child.sendline("cat > " + SCRIPT + ".b64 <<'B64EOF'")
                for i in range(0, len(encoded), 76):
                    self.child.sendline(encoded[i:i + 76])
                self.child.sendline("B64EOF")
                self.child.expect(r"# $", timeout=10)
                self.child.sendline(
                    f"/usr/bin/openssl enc -d -a -in {SCRIPT}.b64 -out {SCRIPT}"
                )
                self.child.expect(r"# $", timeout=10)
                with CYCRIPT_LOCK:
                    self.child.sendline(
                        f"rm -f {OUT}; {PID_COMMAND}; "
                        f"cycript -p $PID {SCRIPT} >/dev/null 2>&1; "
                        f"echo PULTRESULT; cat {OUT} 2>/dev/null; echo PULTEND"
                    )
                    self.child.expect_exact("PULTRESULT", timeout=timeout)
                    self.child.expect_exact("PULTEND", timeout=timeout)
                    return self._clean(self.child.before).strip()
            except Exception as e:
                print(f"BRIDGE ERR: {e}", flush=True)
                self._drop()
                return "Нет связи с iPad"


# Вся работа с iPad идёт одним фоновым исполнителем. Окно никогда не ждёт Cycript.
bridge = Bridge()  # команды
status_bridge = Bridge()  # опрос статуса/обложки, чтобы не блокировать команды
station_cache = {"time": 0, "data": []}
favorites_cache = {"time": 0, "data": []}
similar_cache = {"time": 0, "data": []}
status_cache = {"time": 0, "data": {}, "ttl": 4.5}
art_cache = {"time": 0, "data": b"", "station": "", "ttl": 20.0}
last_track = ""
logo_urls = {}
logo_cache = {}
logo_lock = threading.Lock()

jobs = queue.PriorityQueue()
pending = {}  # kind -> task or None
pending_lock = threading.Lock()
seq = 0
seq_lock = threading.Lock()

PRIORITY = {"action": 0, "volume": 0, "art": 2, "status": 3, "stations": 4, "favorites": 4, "similar": 4}

def enqueue(kind, task, replace=False):
    global seq
    with pending_lock:
        if pending.get(kind) is not None:
            if replace:
                pending[kind] = task
            return
        pending[kind] = task

    def wrapped():
        while True:
            with pending_lock:
                cur = pending.get(kind)
            if cur is None:
                break
            try:
                cur()
            except Exception:
                pass
            with pending_lock:
                if pending.get(kind) is cur:
                    pending[kind] = None
                    break
    with seq_lock:
        seq += 1
        s = seq
    jobs.put((PRIORITY.get(kind, 5), s, wrapped))


def worker():
    while True:
        item = jobs.get()
        try:
            item[2]()
        finally:
            jobs.task_done()


threading.Thread(target=worker, daemon=True).start()


def pending_status():
    """Статус для мгновенного ответа, пока iPad не прислал новый."""
    return {
        "connected": True,
        "playing": False,
        "station": "Загрузка…",
        "stationId": "",
        "track": "",
        "volume": status_cache["data"].get("volume", 0),
        "buffering": False,
        "bufferPercent": 0,
        "statusText": "",
    }


def offline_status():
    return {
        "connected": False,
        "playing": False,
        "station": "Нет связи с iPad",
        "stationId": "",
        "track": "",
        "volume": 0,
        "buffering": False,
        "bufferPercent": 0,
        "statusText": "",
    }


def parse_status(raw):
    try:
        data = json.loads(raw)
        if not isinstance(data, dict) or "connected" not in data:
            raise ValueError("Некорректный ответ")
        return data
    except Exception:
        return offline_status()


def note_track(track):
    """Обложка на iPad меняется вместе с треком, поэтому старый буфер надо сбросить."""
    global last_track
    if track != last_track:
        last_track = track
        art_cache["data"] = b""
        art_cache["time"] = 0
        art_cache["station"] = ""


def job_status():
    with pending_lock:
        if pending.get("action") is not None or pending.get("volume") is not None:
            return status_cache["data"] or pending_status()
    result = parse_status(bridge.run(STATUS, timeout=10))
    status_cache["data"] = result
    status_cache["time"] = time.time()
    note_track(str(result.get("track", "")))
    current = result.get("stationId", "")
    if current and art_cache["station"] and art_cache["station"] != current:
        art_cache["data"] = b""
        art_cache["time"] = 0
        art_cache["station"] = ""
        enqueue("art", job_artwork)
    return result


def cached_status():
    return status_cache["data"] or pending_status()


def request_status():
    if time.time() - status_cache["time"] > 2.0:
        enqueue("status", job_status)
    return cached_status()


def job_artwork():
    raw = bridge.run(ARTWORK, timeout=10).strip()
    data = b""
    ident = ""
    if raw:
        try:
            payload = json.loads(raw)
            ident = str(payload.get("id", ""))
            data = base64.b64decode(payload.get("data", ""))
        except Exception:
            pass
    if data and ident:
        art_cache["data"] = data
        art_cache["time"] = time.time()
        art_cache["station"] = ident


def request_artwork(station=""):
    """Отдаём обложку только если она принадлежит запрошенной станции."""
    age = time.time() - art_cache["time"]
    if station and art_cache["station"] != station:
        enqueue("status", job_status)
        enqueue("art", job_artwork)
        return b""
    if not art_cache["data"] or age > art_cache["ttl"]:
        enqueue("art", job_artwork)
    return art_cache["data"] if age < 300 else b""


def remember_logos(items):
    """Запоминаем адреса маленьких логотипов из родных списков iPad."""
    with logo_lock:
        for item in items or []:
            ident = str(item.get("id", ""))
            url = str(item.get("image", ""))
            if ident and url and url != "null":
                logo_urls[ident] = url


def logo_bytes(station_id):
    """Логотип станции для строки списка: сначала родной адрес, потом запасные."""
    station_id = str(station_id)
    if not station_id:
        return b""
    with logo_lock:
        cached = logo_cache.get(station_id)
        if cached:
            return cached
        own = logo_urls.get(station_id, "")

    candidates = []
    if own:
        candidates.append(own)
    if station_id.startswith("s"):
        candidates.extend([
            f"http://cdn-profiles.tunein.com/{station_id}/images/logoq.png",
            f"http://cdn-radiotime-logos.tunein.com/{station_id}d.png",
            f"http://cdn-profiles.tunein.com/{station_id}/images/logod.png",
        ])

    for address in candidates:
        try:
            with urllib.request.urlopen(address, timeout=6) as response:
                data = response.read()
            if data:
                with logo_lock:
                    if len(logo_cache) > 300:
                        logo_cache.clear()
                    logo_cache[station_id] = data
                return data
        except Exception:
            continue
    return b""


def make_list_job(kind, script, cache):
    def job():
        raw = bridge.run(script, timeout=10)
        try:
            data = json.loads(raw)
            if isinstance(data, list) and data:
                remember_logos(data)
                cache["data"] = data
                cache["time"] = time.time()
        except Exception:
            pass

    return job


def cached_list(kind, script, cache, ttl):
    if not cache["data"] or time.time() - cache["time"] > ttl:
        enqueue(kind, make_list_job(kind, script, cache))
    return cache["data"]


def _parse_tunein_items(body, seen=None):
    found = []
    seen = seen if seen is not None else set()
    def walk(items):
        for item in items or []:
            if item.get("element") != "outline":
                continue
            children = item.get("children") or []
            if children:
                walk(children)
            station_id = item.get("guide_id", "") or item.get("id", "")
            name = item.get("text", "") or item.get("name", "")
            if not station_id or station_id in seen:
                continue
            if not (station_id.startswith("s") or station_id.startswith("p")):
                continue
            if not name or name == "null":
                continue
            seen.add(station_id)
            found.append({
                "id": station_id,
                "name": name,
                "image": item.get("image", "") or "",
                "type": item.get("type", "") or "",
                "sub": item.get("subtext", "") or "",
            })
    walk(body)
    return found


# --- Дополнительные источники: Radio Browser + iTunes Podcasts ---
_RB_STREAM_CACHE = {}
_RB_SERVERS = ["https://de1.api.radio-browser.info", "https://nl1.api.radio-browser.info", "https://at1.api.radio-browser.info"]


def _b64u_encode(s):
    return base64.urlsafe_b64encode(s.encode("utf-8")).decode("ascii").rstrip("=")


def _b64u_decode(s):
    pad = "=" * (-len(s) % 4)
    return base64.urlsafe_b64decode((s + pad).encode("ascii")).decode("utf-8")


def _http_json(url, timeout=10):
    req = urllib.request.Request(url, headers={"User-Agent": "WAVEFAVE/1.0"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode("utf-8", "ignore"))


def _rb_search(name="", tag="", country="", limit=30, order="votes"):
    params = {"limit": str(limit), "hidebroken": "true", "order": order, "reverse": "true"}
    if name:
        params["name"] = name
    if tag:
        params["tag"] = tag
    if country:
        params["countrycode"] = country
    q = urllib.parse.urlencode(params)
    for base in _RB_SERVERS:
        try:
            data = _http_json(f"{base}/json/stations/search?{q}", timeout=10)
            if isinstance(data, list):
                return data
        except Exception:
            continue
    return []


def _rb_top(limit=40):
    for base in _RB_SERVERS:
        try:
            data = _http_json(f"{base}/json/stations/topvote?limit={limit}&hidebroken=true", timeout=10)
            if isinstance(data, list):
                return data
        except Exception:
            continue
    return []


def _rb_to_item(st):
    url = (st.get("url_resolved") or st.get("url") or "").strip()
    uuid = (st.get("stationuuid") or "").strip()
    name = (st.get("name") or "").strip()
    if not url or not name:
        return None
    if uuid:
        _RB_STREAM_CACHE[uuid] = url
        sid = "rb_" + re.sub(r"[^A-Za-z0-9_-]", "", uuid)[:64]
    else:
        sid = "eu_" + _b64u_encode(url)[:180]
    favicon = (st.get("favicon") or "").strip()
    tags = (st.get("tags") or "").replace(",", ", ").strip()
    country = (st.get("country") or "").strip()
    sub = ", ".join([x for x in [country, tags[:60]] if x])
    return {"id": sid, "name": name, "image": favicon, "type": "station", "sub": sub}


def _itunes_search_podcasts(query, limit=20):
    try:
        url = "https://itunes.apple.com/search?" + urllib.parse.urlencode({
            "term": query, "media": "podcast", "limit": str(limit)
        })
        data = _http_json(url, timeout=10)
        items = []
        for r in data.get("results", []) or []:
            feed = r.get("feedUrl") or ""
            name = r.get("collectionName") or r.get("trackName") or ""
            pid = r.get("collectionId") or r.get("trackId")
            if not name or not pid:
                continue
            art = r.get("artworkUrl600") or r.get("artworkUrl100") or ""
            artist = r.get("artistName") or ""
            sid = f"pi_{pid}"
            _PODCAST_FEED_CACHE[sid] = feed
            items.append({"id": sid, "name": name, "image": art, "type": "podcast", "sub": artist})
        return items
    except Exception:
        return []


_PODCAST_FEED_CACHE = {}


def _itunes_podcast_episodes(pid):
    feed = _PODCAST_FEED_CACHE.get(pid, "")
    if not feed and pid.startswith("pi_"):
        raw = pid[3:]
        if raw.isdigit():
            try:
                data = _http_json(f"https://itunes.apple.com/lookup?id={raw}&entity=podcast", timeout=10)
                results = data.get("results", []) or []
                if results:
                    feed = results[0].get("feedUrl") or ""
                    if feed:
                        _PODCAST_FEED_CACHE[pid] = feed
            except Exception:
                pass
    if not feed:
        return []
    return _rss_episodes(feed)


def _rss_episodes(feed_url):
    try:
        req = urllib.request.Request(feed_url, headers={"User-Agent": "WAVEFAVE/1.0"})
        with urllib.request.urlopen(req, timeout=15) as r:
            raw = r.read()
        root = ET.fromstring(raw)
        channel = root.find("channel")
        if channel is None:
            channel = root
        items = []
        for it in channel.findall("item"):
            title = (it.findtext("title") or "").strip()
            enc = it.find("enclosure")
            url = (enc.get("url") if enc is not None else "") or ""
            if not url:
                # try media:content
                for mc in it.iter():
                    if mc.tag.endswith("content") and mc.get("url"):
                        url = mc.get("url")
                        break
            if not title or not url:
                continue
            pub = (it.findtext("pubDate") or "").strip()
            dur = ""
            for ch in it.iter():
                if ch.tag.endswith("duration") and ch.text:
                    dur = ch.text.strip()
                    break
            sub = " · ".join([x for x in [pub[:16], dur] if x])
            eid = "eu_" + _b64u_encode(url)[:220]
            items.append({"id": eid, "name": title, "sub": sub})
            if len(items) >= 60:
                break
        return items
    except Exception:
        return []


def _fetch_tunein(url):
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=10) as response:
        return json.loads(response.read().decode("utf-8", "ignore"))


def browse(category="popular"):
    """Каталог станций и подкастов: TuneIn + Radio Browser + iTunes Podcasts."""
    cat = (category or "popular").strip().lower()
    c_map = {"popular":"popular","music":"music","talk":"talk","news":"news","sports":"sports","podcasts":"podcast","local":"local","world":"world","classical":"classical","jazz":"jazz","oldies":"oldies"}
    c = c_map.get(cat, "popular")
    rb_tags = {
        "music": "pop", "talk": "talk", "news": "news", "sports": "sports",
        "world": "world", "classical": "classical", "jazz": "jazz", "oldies": "oldies",
        "local": "", "popular": ""
    }
    try:
        found, seen = [], set()

        def add(items):
            for item in items or []:
                if not item:
                    continue
                sid = item.get("id", "")
                name = (item.get("name") or "").strip()
                if not sid or not name or sid in seen:
                    continue
                seen.add(sid)
                found.append({
                    "id": sid, "name": name,
                    "image": item.get("image", "") or "",
                    "type": item.get("type", "") or "",
                    "sub": item.get("sub", "") or item.get("subtext", "") or "",
                })

        if cat == "podcasts":
            # iTunes подкасты + TuneIn подкасты
            for q in ["news", "comedy", "music", "technology", "science", "history", "business", "true crime", "society", "education"]:
                add(_itunes_search_podcasts(q, limit=10))
                if len(found) >= 120:
                    break
            # TuneIn podcast browse
            try:
                data = _fetch_tunein("http://opml.radiotime.com/Browse.ashx?" + urllib.parse.urlencode({"c":"podcast","render":"json","formats":"mp3,aac,ogg,hls"}))
                add(_parse_tunein_items(data.get("body", []), seen))
            except Exception:
                pass
            remember_logos(found)
            return found[:120]

        if cat == "popular":
            # Radio Browser top stations
            add([_rb_to_item(st) for st in _rb_top(40) if st])
            # TuneIn popular categories
            for q in ["top hits", "news radio", "jazz", "rock radio", "classical", "chill", "pop", "electronic", "hip hop", "80s", "90s", "ambient", "country"]:
                got = 0
                for item in search(q):
                    if item["id"] in seen:
                        continue
                    add([item])
                    got += 1
                    if got >= 5:
                        break
            # iTunes popular podcasts
            add(_itunes_search_podcasts("popular", limit=15))
            remember_logos(found)
            return found[:140]

        # Other categories: Radio Browser by tag + TuneIn
        tag = rb_tags.get(cat, cat)
        if tag:
            add([_rb_to_item(st) for st in _rb_search(tag=tag, limit=40) if st])
        else:
            add([_rb_to_item(st) for st in _rb_top(40) if st])

        try:
            url = "http://opml.radiotime.com/Browse.ashx?" + urllib.parse.urlencode({
                "c": c, "render": "json", "formats": "mp3,aac,ogg,hls"
            })
            data = _fetch_tunein(url)
            body = data.get("body", [])
            add(_parse_tunein_items(body, seen))
            if len(found) < 30:
                links = []
                for item in body:
                    if item.get("element") == "outline" and item.get("type") == "link" and item.get("URL"):
                        links.append(item["URL"])
                    for ch in item.get("children", []) or []:
                        if ch.get("element") == "outline" and ch.get("type") == "link" and ch.get("URL"):
                            links.append(ch["URL"])
                for link in links[:6]:
                    try:
                        link_url = link
                        if "render=json" not in link_url:
                            link_url += ("&" if "?" in link_url else "?") + "render=json&formats=mp3,aac,ogg,hls"
                        d2 = _fetch_tunein(link_url)
                        add(_parse_tunein_items(d2.get("body", []), seen))
                        if len(found) >= 100:
                            break
                    except Exception:
                        pass
        except Exception:
            pass

        remember_logos(found)
        return found[:120]
    except Exception:
        return []


def search(query=""):
    """Поиск станций и подкастов: TuneIn + Radio Browser + iTunes Podcasts."""
    query = query.strip()
    if not query:
        return []
    found = []
    seen = set()

    def add(items):
        for item in items or []:
            sid = item.get("id", "")
            name = (item.get("name") or "").strip()
            if not sid or not name or sid in seen:
                continue
            seen.add(sid)
            found.append({
                "id": sid,
                "name": name,
                "image": item.get("image", "") or "",
                "type": item.get("type", "") or "",
                "sub": item.get("sub", "") or item.get("subtext", "") or "",
            })

    # TuneIn
    try:
        url = "http://opml.radiotime.com/Search.ashx?" + urllib.parse.urlencode({
            "query": query, "render": "json", "formats": "mp3,aac,ogg,hls"
        })
        data = _http_json(url, timeout=10)
        body = data.get("body", []) if isinstance(data, dict) else []
        tunein = []
        for item in body:
            station_id = item.get("guide_id", "") or item.get("id", "")
            name = item.get("text", "") or item.get("name", "")
            if not station_id or not name or name == "null":
                continue
            if not (station_id.startswith("s") or station_id.startswith("p") or station_id.startswith("t")):
                continue
            tunein.append({
                "id": station_id, "name": name,
                "image": item.get("image", "") or item.get("logo", ""),
                "type": item.get("type", "") or item.get("item", ""),
                "sub": item.get("subtext", "") or "",
            })
        add(tunein)
    except Exception:
        pass

    # Radio Browser (станции)
    try:
        rb = _rb_search(name=query, limit=30)
        add([_rb_to_item(st) for st in rb if st])
        ql = query.lower()
        if any(x in ql for x in ["russia", "russian", "росси", "русск", "moscow", "москв", "питер", "spb"]):
            add([_rb_to_item(st) for st in _rb_search(country="RU", limit=60) if st])
            for extra in ["русское радио", "Москва FM", "Радио России", "Европа Плюс", "Наше Радио"]:
                add([_rb_to_item(st) for st in _rb_search(name=extra, limit=15) if st])
        if any(x in ql for x in ["american", "america", "usa", "сша", "америк"]):
            for cc in ["US", "CA", "MX", "BR", "AR"]:
                add([_rb_to_item(st) for st in _rb_search(country=cc, limit=15) if st])
            for extra in ["NPR", "KEXP", "CBC Radio", "classic rock USA"]:
                add([_rb_to_item(st) for st in _rb_search(name=extra, limit=8) if st])
        if any(x in ql for x in ["europe", "european", "европ"]):
            for cc in ["GB", "FR", "DE", "IT", "ES", "NL", "PL"]:
                add([_rb_to_item(st) for st in _rb_search(country=cc, limit=10) if st])
            for extra in ["BBC Radio", "FIP Radio", "Radio Paradise", "Europa FM"]:
                add([_rb_to_item(st) for st in _rb_search(name=extra, limit=8) if st])
        if any(x in ql for x in ["tech", "technology", "техно", "технолог", "science", "наук"]):
            for extra in ["technology radio", "science radio", "tech talk", "synthwave", "space ambient"]:
                add([_rb_to_item(st) for st in _rb_search(name=extra, limit=10) if st])
        if any(x in ql for x in ["africa", "african", "африк"]):
            for cc in ["ZA", "NG", "KE", "GH", "EG", "MA", "TN", "SN"]:
                add([_rb_to_item(st) for st in _rb_search(country=cc, limit=12) if st])
            for extra in ["afrobeats", "south african radio", "nigerian radio", "kenyan radio", "african gospel"]:
                add([_rb_to_item(st) for st in _rb_search(name=extra, limit=10) if st])
        if any(x in ql for x in ["australia", "australian", "oceania", "new zealand", "австрал", "океан", "новая зеланд"]):
            for cc in ["AU", "NZ", "FJ"]:
                add([_rb_to_item(st) for st in _rb_search(country=cc, limit=20) if st])
            for extra in ["ABC Radio", "Triple J", "RNZ", "KIIS Australia", "Nova FM"]:
                add([_rb_to_item(st) for st in _rb_search(name=extra, limit=10) if st])
        if any(x in ql for x in ["asia", "asian", "ази", "indonesia", "индонез", "japan", "korea", "china", "india", "thailand", "vietnam"]):
            for cc in ["ID", "JP", "KR", "CN", "IN", "TH", "VN", "PH", "MY", "SG"]:
                add([_rb_to_item(st) for st in _rb_search(country=cc, limit=12) if st])
            for extra in ["Prambors", "NHK", "K-pop radio", "Bollywood radio", "J-pop radio", "Tokyo FM"]:
                add([_rb_to_item(st) for st in _rb_search(name=extra, limit=8) if st])
        if any(x in ql for x in ["ethnic", "world music", "этнич", "народн", "folk world", "traditional"]):
            for extra in ["world music", "ethnic radio", "traditional folk", "african music", "oriental music", "celtic music", "latin folk"]:
                add([_rb_to_item(st) for st in _rb_search(name=extra, limit=12) if st])
    except Exception:
        pass

    # iTunes Podcasts
    try:
        add(_itunes_search_podcasts(query, limit=20))
    except Exception:
        pass

    remember_logos(found)
    return found[:120]


def job_action(action):
    raw = bridge.run("(function(){" + action + 'return "ok";})()', timeout=8)
    # Быстро возвращаем управление; актуальный статус подтянет следующий опрос.
    if raw == "Нет связи с iPad":
        enqueue("status", job_status)
        return
    status_cache["time"] = 0  # помечаем статус устаревшим
    enqueue("status", job_status)


def poller():
    while True:
        time.sleep(1.5)
        try:
            if time.time() - status_cache["time"] > 2.0:
                enqueue("status", job_status)
            if time.time() - station_cache["time"] > 120:
                enqueue("stations", make_list_job("stations", STATIONS, station_cache))
            if time.time() - favorites_cache["time"] > 120:
                enqueue("favorites", make_list_job("favorites", FAVORITES, favorites_cache))
            if time.time() - similar_cache["time"] > 120:
                enqueue("similar", make_list_job("similar", SIMILAR, similar_cache))
        except Exception:
            pass


threading.Thread(target=poller, daemon=True).start()


def command(name, value="", query=""):
    """Отвечаем окну сразу, а действие выполняем в фоновом исполнителе."""
    answer = "Неизвестная команда"
    action = ""

    if name == "play":
        if value:
            if not re.fullmatch(r"[A-Za-z0-9_-]+", value):
                answer = "Неверный номер станции"
            elif query:
                clean = query.replace("\\", "\\\\").replace('"', '\\"')[:120]
                action = "var actionResult = " + (SEARCH_PLAY % (clean, value)) + ";"
                answer = "Станция включена"
            else:
                action = "var actionResult = " + (PLAY_ID % value) + ";"
                answer = "Станция включена"
        else:
            action = "var actionResult = " + (BUTTON % "playButton") + ";"
            answer = "Воспроизведение продолжено"
    elif name == "pause":
        action = "var actionResult = " + (BUTTON % "pauseButton") + ";"
        answer = "Пауза"
    elif name == "stop":
        action = "var actionResult = " + (BUTTON % "stopButton") + ";"
        answer = "Остановлено"
    elif name == "prev":
        action = "var actionResult = " + (BUTTON % "rewindButton") + ";"
        answer = "Назад"
    elif name == "ff":
        action = "var actionResult = " + (BUTTON % "ffButton") + ";"
        answer = "Вперёд"
    elif name == "rec":
        action = "var actionResult = " + (BUTTON % "recButton") + ";"
        answer = "Запись переключена"
    elif name == "favorite":
        action = "var actionResult = " + FAVORITE + ";"
        answer = "Избранное переключено"
    elif name == "volume":
        try:
            level = max(0.0, min(1.0, float(value) / 100.0))
        except ValueError:
            answer = "Неверное значение громкости"
        else:
            action = "var actionResult = " + (VOLUME % f"{level:.4f}") + ";"
            answer = "Громкость изменена"

    if action:
        kind = "volume" if name == "volume" else "action"
        replace = name == "volume"
        enqueue(kind, lambda: job_action(action), replace=replace)
        fresh = dict(cached_status())
        # Оптимистичное обновление, чтобы пульт не откатывал кнопку до следующего опроса.
        if name == "play":
            fresh["playing"] = True
        elif name in ("pause", "stop"):
            fresh["playing"] = False
        elif name == "volume":
            try:
                fresh["volume"] = max(0, min(100, int(float(value))))
            except Exception:
                pass
        status_cache["data"] = {**status_cache.get("data", {}), **{k: fresh[k] for k in fresh if k in ("playing","volume")}}
    else:
        fresh = cached_status()

    return {"answer": answer, "status": fresh}


def resolve_stream_url(station_id):
    if not station_id or not re.fullmatch(r"[A-Za-z0-9_-]+", station_id):
        return {"ok": False, "error": "Неверный номер станции"}

    # Прямая ссылка, закодированная в id (подкасты RSS/itunes)
    if station_id.startswith("eu_"):
        try:
            u = _b64u_decode(station_id[3:])
            if u.startswith("http://") or u.startswith("https://"):
                return {"ok": True, "url": u, "media_type": ""}
        except Exception:
            pass
        return {"ok": False, "error": "Не удалось декодировать поток"}

    # Radio Browser станция
    if station_id.startswith("rb_"):
        uuid = station_id[3:]
        u = _RB_STREAM_CACHE.get(uuid, "")
        if not u:
            for base in _RB_SERVERS:
                try:
                    data = _http_json(f"{base}/json/stations/byuuid?uuids={uuid}", timeout=10)
                    if isinstance(data, list) and data:
                        u = (data[0].get("url_resolved") or data[0].get("url") or "").strip()
                        if u:
                            _RB_STREAM_CACHE[uuid] = u
                        break
                except Exception:
                    continue
        if u:
            return {"ok": True, "url": u, "media_type": ""}
        return {"ok": False, "error": "Поток станции не найден"}

    # TuneIn (станции s..., подкасты p..., эпизоды t...)
    url = "http://opml.radiotime.com/Tune.ashx?" + urllib.parse.urlencode({
        "id": station_id, "render": "json", "formats": "mp3,aac,ogg,hls",
        "partnerId": "RadioTime", "version": "2"
    })
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
        with urllib.request.urlopen(req, timeout=15) as r:
            data = json.loads(r.read().decode("utf-8", "ignore"))
        body = data.get("body", [])
        for item in body:
            if item.get("element") == "audio" and item.get("url"):
                u = item["url"]
                if "notcompatible" in u.lower():
                    continue
                # Отсекаем веб-страницы вместо прямого аудио
                if any(x in u.lower() for x in ["anchor.fm/s/", "spotify.com/episode", "spotify.com/show"]):
                    return {"ok": False, "error": "У этого подкаста нет прямого аудиопотока"}
                if "anchor.fm" in u and "/podcast/play/" in u:
                    try:
                        hr = urllib.request.Request(u, headers={"User-Agent": "Mozilla/5.0"})
                        with urllib.request.urlopen(hr, timeout=10) as resp:
                            ct = (resp.headers.get("Content-Type") or "").lower()
                            final = resp.geturl().lower()
                        if "html" in ct or "anchor.fm" in final or "spotify.com" in final:
                            return {"ok": False, "error": "У этого подкаста нет прямого аудиопотока"}
                    except Exception:
                        pass
                return {"ok": True, "url": u, "media_type": item.get("media_type", "")}
        return {"ok": False, "error": "Поток не найден"}
    except Exception as e:
        return {"ok": False, "error": str(e)[:120]}


def podcast_episodes(podcast_id):
    if not podcast_id or not re.fullmatch(r"(p[0-9]+|pi_[0-9]+)", podcast_id):
        return {"ok": False, "error": "Неверный номер подкаста"}

    # iTunes / RSS подкаст
    if podcast_id.startswith("pi_"):
        eps = _itunes_podcast_episodes(podcast_id)
        if eps:
            return {"ok": True, "episodes": eps[:60]}
        return {"ok": False, "error": "Не удалось загрузить выпуски подкаста"}

    # TuneIn подкаст
    url = "http://opml.radiotime.com/Tune.ashx?" + urllib.parse.urlencode({"id": podcast_id, "c": "pbrowse"})
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
        with urllib.request.urlopen(req, timeout=15) as r:
            root = ET.fromstring(r.read())
        items = []
        for node in root.iter("outline"):
            if node.get("type") != "audio":
                continue
            gid = node.get("guide_id", "")
            text = node.get("text", "")
            sub = node.get("subtext", "")
            if not gid or not text:
                continue
            items.append({"id": gid, "name": text, "sub": sub})
        if items:
            return {"ok": True, "episodes": items[:60]}
        return {"ok": False, "error": "У этого подкаста нет доступных выпусков"}
    except Exception as e:
        return {"ok": False, "error": str(e)[:120]}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def _send(self, obj, code=200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _send_bytes(self, body, content_type, code=200):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "max-age=30")
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _proxy_stream(self, station_id):
        resolved = resolve_stream_url(station_id)
        if not resolved.get("ok") or not resolved.get("url"):
            self._send({"ok": False, "error": resolved.get("error", "Поток не найден")}, 404)
            return
        upstream = resolved["url"]
        try:
            req = urllib.request.Request(upstream, headers={
                "User-Agent": "Mozilla/5.0",
                "Accept": "*/*",
                "Icy-MetaData": "0",
            })
            resp = urllib.request.urlopen(req, timeout=15)
        except Exception as e:
            self._send({"ok": False, "error": str(e)[:120]}, 502)
            return
        ctype = resp.headers.get("Content-Type") or "audio/mpeg"
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Accept-Ranges", "none")
        self.end_headers()
        try:
            while True:
                chunk = resp.read(16384)
                if not chunk:
                    break
                self.wfile.write(chunk)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
            pass
        finally:
            try:
                resp.close()
            except Exception:
                pass

    def do_GET(self):
        parts = urlparse(self.path)
        if parts.path == "/status":
            self._send(request_status())
        elif parts.path == "/stations":
            self._send(cached_list("stations", STATIONS, station_cache, 120))
        elif parts.path == "/favorites":
            self._send(cached_list("favorites", FAVORITES, favorites_cache, 120))
        elif parts.path == "/similar":
            self._send(cached_list("similar", SIMILAR, similar_cache, 120))
        elif parts.path == "/search":
            query = parse_qs(parts.query).get("q", [""])[0]
            self._send(search(query))
        elif parts.path == "/browse":
            cat = parse_qs(parts.query).get("c", ["popular"])[0]
            self._send(browse(cat))
        elif parts.path == "/artwork":
            query = parse_qs(parts.query)
            station = query.get("station", [""])[0]
            image = request_artwork(station)
            if image:
                self._send_bytes(image, "image/jpeg")
            else:
                self._send_bytes(b"", "image/jpeg", 204)
        elif parts.path == "/station-image":
            station = parse_qs(parts.query).get("id", [""])[0]
            image = logo_bytes(station)
            if image:
                kind = "image/png" if image.startswith(b"\x89PNG") else "image/jpeg"
                self._send_bytes(image, kind)
            else:
                self._send_bytes(b"", "image/jpeg", 204)
        elif parts.path == "/stream-url":
            station = parse_qs(parts.query).get("id", [""])[0]
            self._send(resolve_stream_url(station))
        elif parts.path == "/podcast":
            pid = parse_qs(parts.query).get("id", [""])[0]
            self._send(podcast_episodes(pid))
        elif parts.path == "/proxy-stream":
            station = parse_qs(parts.query).get("id", [""])[0]
            self._proxy_stream(station)
        elif parts.path == "/command":
            params = parse_qs(parts.query)
            name = params.get("name", [""])[0]
            value = params.get("value", [""])[0]
            query = params.get("q", [""])[0]
            print(f"CMD {name} value={value} q={query}", flush=True)
            self._send(command(name, value, query))
        else:
            self._send({"answer": "Нет такого адреса"}, 404)


if __name__ == "__main__":
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    print(f"Помощник радио слушает {HOST}:{PORT}", flush=True)
    server.serve_forever()
