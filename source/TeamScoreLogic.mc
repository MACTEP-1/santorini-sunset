using Toybox.Application.Storage;
using Toybox.Lang;

//
// TeamScoreLogic.mc - foreground bookkeeping for the optional "Follow a
// team" score line. Identical copy in rossonero and santorini-sunset (keep
// them in sync); milan-personal's ScoreLogic.mc is the same logic.
//
// Each background run (TeamScoreService.mc) fetches ONE team - several
// requests in one run didn't fit Garmin's 30-second background limit on a
// real watch (found on milan-personal 1.4.0, Dec 2026: the face showed
// "CHE v CRY" all match long while the simulator had the score). This
// module decides which team comes next:
//   - a team with a match about to start or in progress is "active", and
//     active teams are checked every run (taking turns if several are);
//   - when nothing is active, the teams take turns, so each one's
//     schedule is refreshed every 15 minutes with three teams.
// Each run's matches are merged into the stored list, replacing only that
// team's previous entries.
//
module TeamScoreLogic {

    // 4 = live, 3 = kicked off but the delayed data hasn't switched to
    // live yet, 2 = recently finished, 1 = about to start, 0 = don't show.
    // A match that has just kicked off outranks another team's final
    // score (changed after Milan-Parma, Dec 2026: the face kept showing
    // Real Madrid's FT result for the first minutes of Milan's match).
    function matchRank(m as Lang.Dictionary, now as Lang.Number) as Lang.Number {
        var k = m["k"];
        var s = m["s"];
        if (!(k instanceof Lang.Number) || !(s instanceof Lang.String)) {
            return 0;
        }
        if (s.equals("IN_PLAY") || s.equals("PAUSED") || s.equals("EXTRA_TIME") || s.equals("PENALTY_SHOOTOUT")) {
            // Time-boxed so a stale "live" score can't stick around forever
            // if the phone drops off mid-match.
            return (now < k + 4 * 3600) ? 4 : 0;
        }
        if (s.equals("FINISHED") || s.equals("AWARDED")) {
            return (now >= k && now < k + 5 * 3600) ? 2 : 0;
        }
        if (s.equals("SCHEDULED") || s.equals("TIMED")) {
            if (now >= k && now < k + 3 * 3600) {
                return 3;
            }
            return (now >= k - 90 * 60 && now < k) ? 1 : 0;
        }
        return 0; // POSTPONED, SUSPENDED, CANCELLED
    }

    function storedList() as Lang.Array {
        var data = Storage.getValue("teamScore");
        if (data instanceof Lang.Dictionary) {
            var list = (data as Lang.Dictionary)["m"];
            if (list instanceof Lang.Array) {
                return list as Lang.Array;
            }
        }
        return [];
    }

    // Replace team `tid`'s entries with `fresh`. Also drops anything that
    // kicked off more than 6 hours ago, and any other team's copy of a
    // match that's in `fresh` (two followed teams playing each other).
    function merge(tid as Lang.Number, fresh as Lang.Array, now as Lang.Number) as Void {
        var keep = [] as Lang.Array<Lang.Dictionary>;
        var old = storedList();
        noteGoal(old, fresh, now);
        for (var i = 0; i < old.size(); i += 1) {
            var o = old[i];
            if (o instanceof Lang.Dictionary && o["tid"] instanceof Lang.Number && o["tid"] != tid
                    && o["k"] instanceof Lang.Number && (o["k"] as Lang.Number) > now - 6 * 3600
                    && !contains(fresh, o)) {
                keep.add(o);
            }
        }
        for (var i = 0; i < fresh.size(); i += 1) {
            var f = fresh[i];
            if (f instanceof Lang.Dictionary) {
                keep.add(f);
            }
        }
        Storage.setValue("teamScore", { "t" => now, "m" => keep });
    }

    // Set when a goal was just noted, so the face only has to look in
    // Storage when there's something new (and on each wrist raise).
    var goalPending as Lang.Boolean = false;

    // If a followed team's own goal count went up since the last fetch,
    // leave a note for the face ("teamGoal"); it plays the goal animation
    // on the next wrist raise. Goals against are ignored. Needs an earlier
    // copy of the same match to compare with, so switching the feature on
    // mid-match doesn't replay goals that already happened.
    function noteGoal(old as Lang.Array, fresh as Lang.Array, now as Lang.Number) as Void {
        for (var i = 0; i < fresh.size(); i += 1) {
            var f = fresh[i];
            if (f instanceof Lang.Dictionary && f["us"] instanceof Lang.String && matchRank(f, now) > 0) {
                for (var j = 0; j < old.size(); j += 1) {
                    var o = old[j];
                    if (o instanceof Lang.Dictionary && o["tid"] == f["tid"] && contains([o], f)
                            && ourGoals(f, f["us"] as Lang.String) > ourGoals(o, f["us"] as Lang.String)) {
                        Storage.setValue("teamGoal", {
                            "t" => now,
                            "text" => "" + f["h"] + " " + f["hg"] + "-" + f["ag"] + " " + f["a"]
                        });
                        goalPending = true;
                    }
                }
            }
        }
    }

    // -1 (not known yet, i.e. before kickoff) counts as 0.
    function ourGoals(m as Lang.Dictionary, side as Lang.String) as Lang.Number {
        var g = side.equals("h") ? m["hg"] : m["ag"];
        return (g instanceof Lang.Number && (g as Lang.Number) > 0) ? g as Lang.Number : 0;
    }

    function contains(list as Lang.Array, m as Lang.Dictionary) as Lang.Boolean {
        for (var i = 0; i < list.size(); i += 1) {
            var x = list[i];
            if (x instanceof Lang.Dictionary && x["k"] == m["k"]
                    && x["h"] instanceof Lang.String && m["h"] instanceof Lang.String
                    && (x["h"] as Lang.String).equals(m["h"] as Lang.String)
                    && x["a"] instanceof Lang.String && m["a"] instanceof Lang.String
                    && (x["a"] as Lang.String).equals(m["a"] as Lang.String)) {
                return true;
            }
        }
        return false;
    }

    function teamActive(id as Lang.Number, list as Lang.Array, now as Lang.Number) as Lang.Boolean {
        for (var i = 0; i < list.size(); i += 1) {
            var m = list[i];
            if (m instanceof Lang.Dictionary && m["tid"] == id) {
                var r = matchRank(m, now);
                if (r == 1 || r == 3 || r == 4) {
                    return true;
                }
            }
        }
        return false;
    }

    // The team the next background run should fetch.
    function nextTeam(last as Lang.Number or Null, now as Lang.Number) as Lang.Number {
        var ids = TeamScore.teamIds();
        if (ids.size() == 0) {
            return 0;
        }
        var list = storedList();
        var active = [] as Lang.Array<Lang.Number>;
        for (var i = 0; i < ids.size(); i += 1) {
            var id = ids[i] as Lang.Number;
            if (teamActive(id, list, now)) {
                active.add(id);
            }
        }
        var pool = (active.size() > 0) ? active : ids;
        var idx = (last == null) ? -1 : pool.indexOf(last);
        return pool[(idx + 1) % pool.size()] as Lang.Number;
    }
}
