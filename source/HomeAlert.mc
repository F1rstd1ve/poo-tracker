import Toybox.Lang;
import Toybox.Position;
import Toybox.Timer;
import Toybox.WatchUi;

// Startpunkt-Hinweis (optional, off by default): reminds to end the recording
// when coming back to where the Spaziergang started.
//   Startpunkt = first fix with usable GPS after START
//   not armed --(≥ radius + 150 m away)--> scharf --(≤ radius, recording)--> Hinweis
// The Hinweis vibrates + chimes like the Rückweg-Alarm and asks "Aufzeichnung
// beenden?": Ja pauses and opens the stop screen (Speichern / Verwerfen /
// Weiter), Nein closes it. Without an answer it repeats every 60 s, at most
// 3 times. After that it only comes again once the walk led away from the
// start once more. Never while paused, never on top of the Rückweg-Alarm
// (the bag comes first; the Hinweis follows with the next position).
module HomeAlert {

    const ARM_EXTRA_M = 150.0;
    const REPEAT_MS = 60000;
    const MAX_ALERTS = 3;

    var start as Position.Location? = null;
    var armed as Boolean = false;
    var shown as Boolean = false;
    var alerts as Number = 0;
    var repeatTimer as Timer.Timer? = null;
    var pauseTimer as Timer.Timer? = null;

    // A new Spaziergang: the current position is the Startpunkt if GPS is good.
    function reset() as Void {
        start = null;
        armed = false;
        alerts = 0;
        var info = GpsService.lastInfo;
        if (info != null && info.position != null && info.accuracy >= Position.QUALITY_USABLE) {
            start = info.position;
        }
    }

    function armDistance() as Float {
        return Settings.homeRadius + ARM_EXTRA_M;
    }

    // Every position while a Spaziergang is open. The Startpunkt is kept even
    // with the Hinweis switched off, so it can be switched on during the walk.
    function update(info as Position.Info, here as Position.Location) as Void {
        var s = start;
        if (s == null) {
            if (info.accuracy >= Position.QUALITY_USABLE) {
                start = here;
            }
            return;
        }
        var dist = GeoUtil.distance(here, s);
        if (shown && dist >= armDistance()) {
            // Walked on without answering: the old question is stale.
            shown = false;
            stopRepeat();
        }
        if (!armed) {
            if (dist >= armDistance()) {
                armed = true;
            }
            return;
        }
        if (!Settings.homeAlert || shown || !WalkSession.isRecording() || ReturnAlarm.isActive()) {
            return;
        }
        if (dist <= Settings.homeRadius) {
            armed = false;
            show();
        }
    }

    function show() as Void {
        shown = true;
        alerts = 0;
        fire();
        var t = new Timer.Timer();
        t.start(new Lang.Method(HomeAlert, :onRepeat), REPEAT_MS, true);
        repeatTimer = t;
        WatchUi.pushView(
            new WatchUi.Confirmation(WatchUi.loadResource(Rez.Strings.HomeAlertQuestion) as String),
            new HomeAlertDelegate(), WatchUi.SLIDE_UP);
    }

    function fire() as Void {
        alerts++;
        Feedback.alarm();
    }

    function onRepeat() as Void {
        if (!shown || alerts >= MAX_ALERTS) {
            stopRepeat();
            return;
        }
        fire();
    }

    function stopRepeat() as Void {
        var t = repeatTimer;
        if (t != null) {
            t.stop();
        }
        repeatTimer = null;
    }

    // Answer on the Hinweis (BACK counts as "Nein").
    function answered(end as Boolean) as Void {
        shown = false;
        stopRepeat();
        if (end) {
            // The confirmation closes itself after onResponse; open the stop
            // screen right after that.
            var t = new Timer.Timer();
            t.start(new Lang.Method(HomeAlert, :openStop), 50, false);
            pauseTimer = t;
        }
    }

    // Like START: pause and show the stop screen (Speichern / Verwerfen / Weiter).
    function openStop() as Void {
        pauseTimer = null;
        if (!WalkSession.isRecording()) {
            return;
        }
        WalkSession.pause();
        Feedback.vibe();
        PauseMenu.open();
    }

    // Switch for the start menu and the Aktionsmenü.
    function menuItem() as WatchUi.ToggleMenuItem {
        return new WatchUi.ToggleMenuItem(Rez.Strings.HomeAlertItem,
            {:enabled => Rez.Strings.HomeAlertOn, :disabled => Rez.Strings.HomeAlertOff},
            :homeAlert, Settings.homeAlert, null);
    }
}

class HomeAlertDelegate extends WatchUi.ConfirmationDelegate {

    function initialize() {
        ConfirmationDelegate.initialize();
    }

    function onResponse(response as WatchUi.Confirm) as Boolean {
        HomeAlert.answered(response == WatchUi.CONFIRM_YES);
        return true;
    }
}
