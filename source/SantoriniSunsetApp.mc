using Toybox.Application;
using Toybox.Application.Storage;
using Toybox.Background;
using Toybox.Lang;
using Toybox.System;
using Toybox.Time;
using Toybox.WatchUi;

// App version - shown in the on-device Customize menu's title (see
// garmin-shared-src/SettingsMenu.mc). Bump on every push, same value
// typed into the Store dashboard when updating this project's Beta
// listing. See rossonero/source/RossoneroApp.mc's comment and the
// project status doc's "Versioning introduced" section for the full
// MAJOR.MINOR.PATCH scheme. 1.0.1 = step-progress-ring rendering fix;
// 1.1.0 = this round, ring now also shown in Analog mode (MINOR, a real
// behavior change, not just a fix).
// 1.3.0 = optional "Follow a team" score line (TeamScoreService.mc),
// vivoactive5 dropped, Auto background (drawing on non-AMOLED screens).
const APP_VERSION = "1.3.0";

// (:background) because Garmin also constructs the App class inside the
// 5-minute background process of the optional Follow-a-team score line
// (TeamScoreService.mc). Keep initialize()/onStart() light: they run
// there too, with very little memory.
(:background)
class SantoriniSunsetApp extends Application.AppBase {
    function initialize() {
        AppBase.initialize();
    }
    function onStart(state as Lang.Dictionary?) as Void {
    }
    function onStop(state as Lang.Dictionary?) as Void {
    }
    function getInitialView() as [ WatchUi.Views ] or [ WatchUi.Views, WatchUi.InputDelegates ] {
        // Foreground only, so this is where the score fetch gets
        // switched on/off to match the settings.
        updateScoreSchedule();
        // WatchFaceInputDelegate (garmin-shared-src) wires up long-press-to-swap-
        // fields - see that file and SantoriniSunsetView.mc's
        // toggleAltFields().
        var view = new SantoriniSunsetView();
        return [ view, new WatchFaceInputDelegate(view) ];
    }
    function onSettingsChanged() as Void {
        updateScoreSchedule();
        WatchUi.requestUpdate();
    }

    // ---- Optional "Follow a team" score line ----------------------------

    // Fetch every 5 minutes (the shortest Garmin allows) only while the
    // feature is on with a team and key set; otherwise no background
    // wake-ups at all, so users who never turn it on pay nothing for it.
    function updateScoreSchedule() as Void {
        if (!(Toybox has :Background)) {
            return;
        }
        if (TeamScore.enabled()) {
            Background.registerForTemporalEvent(new Time.Duration(5 * 60));
        } else {
            Background.deleteTemporalEvent();
        }
    }

    function getServiceDelegate() as [ System.ServiceDelegate ] {
        return [ new TeamScoreService() ];
    }

    // Only a successful fetch (has an "m" list) replaces the stored
    // result; errors are ignored so a dropped phone connection doesn't
    // blank out the last known score.
    function onBackgroundData(data as Application.PersistableType) as Void {
        if (data instanceof Lang.Dictionary && (data as Lang.Dictionary)["m"] != null) {
            Storage.setValue("teamScore", data as Lang.Dictionary);
            System.println("TeamScore: saved on the watch face side");
            WatchUi.requestUpdate();
        } else {
            System.println("TeamScore: background reported an error or the feature is off");
        }
    }
    // On-device "Customize" settings (hold the button in watch-face
    // selection mode) - see garmin-shared-src/SettingsMenu.mc for the full
    // explanation. SettingsMenu/SettingsDelegate now come from that
    // shared file (via monkey.jungle's sourcePath), not a per-project
    // class - class names dropped their "SantoriniSunset" prefix
    // accordingly.
    // Only applies to watch faces/data fields, which this is.
    function getSettingsView() as [ WatchUi.Views ] or [ WatchUi.Views, WatchUi.InputDelegates ] or Null {
        return [ new SettingsMenu(), new SettingsDelegate() ];
    }
}
function getApp() as SantoriniSunsetApp {
    return Application.getApp() as SantoriniSunsetApp;
}
