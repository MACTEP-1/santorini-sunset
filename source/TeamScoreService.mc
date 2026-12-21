using Toybox.Application.Properties;
using Toybox.Application.Storage;
using Toybox.Background;
using Toybox.Communications;
using Toybox.Lang;
using Toybox.System;
using Toybox.Time;
using Toybox.Time.Gregorian;

//
// TeamScoreService.mc - optional "Follow a team" score line (up to 3 clubs).
// Identical copy in rossonero and santorini-sunset (keep them in sync).
// milan-personal has its own version (MilanScoreService.mc + ScoreLogic.mc).
//
// OFF by default. The user turns it on in the Garmin Connect app settings,
// picks up to three clubs, and pastes in their OWN free football-data.org
// API key - there is no shared key and no server of ours involved, so
// every user has their own rate limit (free plan: 10 requests/minute; this
// makes one request every 5 minutes) and nothing about them reaches us.
//
// When on, Garmin wakes TeamScoreService every 5 minutes in a separate,
// low-memory background process. Each run asks football-data.org for ONE
// club's matches from yesterday to tomorrow (UTC), shrinks each match to a
// few small fields, and hands them to the foreground via Background.exit()
// -> <App>.onBackgroundData() -> TeamScoreLogic.merge() -> Storage.
// TeamScoreLogic.nextTeam() picks which club the next run fetches: clubs
// with a match about to start or in progress every run (taking turns if
// several), otherwise all clubs in turn. The view's teamScoreText()
// decides what (if anything) to show on the date line. Free-plan scores
// are delayed by an amount football-data.org doesn't state; confirmed on a
// real Venu 2 (milan-personal, Nov 2026) that the score updates in play.
//

// Settings helpers, shared by the background service and the view.
(:background)
module TeamScore {

    const MAX_TEAMS = 3;

    // On, at least one team chosen, and a key entered.
    function enabled() as Lang.Boolean {
        var on = Properties.getValue("FollowTeam");
        if (!(on instanceof Lang.Boolean) || !(on as Lang.Boolean)) {
            return false;
        }
        return teamIds().size() > 0 && apiKey().length() > 0;
    }

    // The chosen teams in priority order, without blanks or repeats:
    // Team 1 (its list pick, or the typed-in ID when the list is on
    // "Other"), then Team 2 and Team 3 (0 = "None").
    function teamIds() as Lang.Array<Lang.Number> {
        var ids = [] as Lang.Array<Lang.Number>;
        var first = numberSetting("FollowTeamId");
        if (first <= 0) {
            first = numberSetting("FollowTeamCustomId");
        }
        addTeam(ids, first);
        addTeam(ids, numberSetting("FollowTeam2Id"));
        addTeam(ids, numberSetting("FollowTeam3Id"));
        return ids;
    }

    function addTeam(ids as Lang.Array<Lang.Number>, id as Lang.Number) as Void {
        if (id > 0 && ids.indexOf(id) < 0 && ids.size() < MAX_TEAMS) {
            ids.add(id);
        }
    }

    function numberSetting(key as Lang.String) as Lang.Number {
        var v = Properties.getValue(key);
        return (v instanceof Lang.Number) ? v as Lang.Number : 0;
    }

    function apiKey() as Lang.String {
        var key = Properties.getValue("FootballDataKey");
        return (key instanceof Lang.String) ? key : "";
    }
}

(:background)
class TeamScoreService extends System.ServiceDelegate {

    // Safety cap - the window is 3 days and a club rarely plays more than
    // once in that.
    const MAX_MATCHES = 3;

    private var _teamId as Lang.Number = 0;

    function initialize() {
        ServiceDelegate.initialize();
    }

    // ONE request per run. Several requests chained in one run took longer
    // than Garmin's 30-second limit for a background run on a real watch
    // (requests go over Bluetooth through the phone), so the run was cut
    // off before saving anything - found on milan-personal 1.4.0, Dec 2026.
    // The foreground decides which team is next (TeamScoreLogic.nextTeam)
    // and stores it in "teamNextTid".
    function onTemporalEvent() as Void {
        if (!TeamScore.enabled()) {
            Background.exit({ "err" => "off" });
            return;
        }
        var ids = TeamScore.teamIds();
        var next = Storage.getValue("teamNextTid");
        _teamId = (next instanceof Lang.Number && ids.indexOf(next) >= 0) ? next as Lang.Number : ids[0];

        var now = Time.now();
        var day = new Time.Duration(Gregorian.SECONDS_PER_DAY);
        var from = now.subtract(day) as Time.Moment;
        var to = now.add(day);

        // Query string built by hand rather than relying on
        // makeWebRequest to append GET parameters.
        var url = "https://api.football-data.org/v4/teams/" + _teamId.format("%d")
            + "/matches?dateFrom=" + utcDate(from) + "&dateTo=" + utcDate(to);

        Communications.makeWebRequest(url, null, {
            :method => Communications.HTTP_REQUEST_METHOD_GET,
            :headers => { "X-Auth-Token" => TeamScore.apiKey() },
            :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
        }, method(:onResponse));
    }

    // Error codes worth knowing when reading the Debug Console:
    //   -104 = no phone connection, -300 = timed out,
    //   -402 = response too large, -403 = out of memory,
    //   400 = bad request, 403 = bad/missing key, 404 = unknown team ID,
    //   429 = rate limited.
    function onResponse(code as Lang.Number, data as Lang.Dictionary or Lang.String or Null) as Void {
        System.println("TeamScore: team " + _teamId.format("%d") + " HTTP " + code.format("%d"));
        if (code != 200 || !(data instanceof Lang.Dictionary)) {
            // No "m" key: the foreground keeps the last good result and
            // just moves on to the next team.
            Background.exit({ "err" => code, "tid" => _teamId });
            return;
        }

        var out = [] as Lang.Array<Lang.Dictionary>;
        var raw = (data as Lang.Dictionary)["matches"];
        if (raw instanceof Lang.Array) {
            for (var i = 0; i < raw.size() && out.size() < MAX_MATCHES; i += 1) {
                var m = raw[i];
                if (m instanceof Lang.Dictionary) {
                    var small = shrink(m);
                    if (small != null) {
                        small["tid"] = _teamId;
                        // Which side is ours - so only OUR goals trigger the
                        // goal animation (see TeamScoreLogic.noteGoal).
                        var ht = m["homeTeam"];
                        small["us"] = (ht instanceof Lang.Dictionary && ht["id"] == _teamId) ? "h" : "a";
                        out.add(small);
                        System.println("TeamScore:   " + small["h"] + " v " + small["a"]
                            + " status=" + small["s"] + " kickoff=" + m["utcDate"]
                            + " goals=" + small["hg"] + "-" + small["ag"]);
                    }
                }
            }
        }
        Background.exit({ "t" => Time.now().value(), "tid" => _teamId, "m" => out });
    }

    // One match -> {k: kickoff (Unix seconds), s: status, h/a: 3-letter
    // team codes, hg/ag: goals (-1 = not known yet)}.
    function shrink(m as Lang.Dictionary) as Lang.Dictionary or Null {
        var kick = parseUtc(m["utcDate"]);
        var home = m["homeTeam"];
        var away = m["awayTeam"];
        if (kick == null || !(home instanceof Lang.Dictionary) || !(away instanceof Lang.Dictionary)) {
            return null;
        }

        var hg = -1;
        var ag = -1;
        var score = m["score"];
        if (score instanceof Lang.Dictionary) {
            // football-data.org v4 keeps the running score in fullTime
            // during a live match; fall back to halfTime just in case.
            var goals = score["fullTime"];
            if (!(goals instanceof Lang.Dictionary) || !(goals["home"] instanceof Lang.Number)) {
                goals = score["halfTime"];
            }
            if (goals instanceof Lang.Dictionary) {
                if (goals["home"] instanceof Lang.Number) { hg = goals["home"] as Lang.Number; }
                if (goals["away"] instanceof Lang.Number) { ag = goals["away"] as Lang.Number; }
            }
        }

        var status = m["status"];
        return {
            "k" => kick,
            "s" => (status instanceof Lang.String) ? status : "",
            "h" => teamCode(home),
            "a" => teamCode(away),
            "hg" => hg,
            "ag" => ag
        };
    }

    function teamCode(t as Lang.Dictionary) as Lang.String {
        var tla = t["tla"];
        if (tla instanceof Lang.String && tla.length() > 0) {
            return tla;
        }
        var name = t["shortName"];
        if (name instanceof Lang.String && name.length() > 0) {
            var cut = (name.length() > 3) ? name.substring(0, 3) : name;
            if (cut != null) {
                return cut.toUpper();
            }
        }
        return "?";
    }

    // "2026-11-29T19:45:00Z" -> Unix seconds. Gregorian.moment() treats
    // its inputs as UTC, which is what football-data.org sends.
    function parseUtc(s) as Lang.Number or Null {
        if (!(s instanceof Lang.String) || s.length() < 16) {
            return null;
        }
        var y = part(s, 0, 4);
        var mo = part(s, 5, 7);
        var d = part(s, 8, 10);
        var h = part(s, 11, 13);
        var mi = part(s, 14, 16);
        if (y == null || mo == null || d == null || h == null || mi == null) {
            return null;
        }
        var moment = Gregorian.moment({
            :year => y, :month => mo, :day => d,
            :hour => h, :minute => mi, :second => 0
        });
        return moment.value();
    }

    function part(s as Lang.String, from as Lang.Number, to as Lang.Number) as Lang.Number or Null {
        var piece = s.substring(from, to);
        return (piece == null) ? null : piece.toNumber();
    }

    // Moment -> "YYYY-MM-DD" in UTC.
    function utcDate(m as Time.Moment) as Lang.String {
        var i = Gregorian.utcInfo(m, Time.FORMAT_SHORT);
        return i.year.format("%04d") + "-" + (i.month as Lang.Number).format("%02d") + "-" + i.day.format("%02d");
    }
}
