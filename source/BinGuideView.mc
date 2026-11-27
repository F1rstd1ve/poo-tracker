import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.Timer;
import Toybox.WatchUi;

// Mülleimer-Führung: big compass arrow + distance to the target bin (nearest,
// Hundekot-Behälter preferred within +20 m); every bin within 200 m as a small
// marker at the screen edge in its direction.
// Open Sackdepots come first: each is a red marker at the edge, and while one
// is open the big arrow turns red and points to the nearest one; the target
// bin then stays highlighted at the edge with its distance below.
class BinGuideView extends WatchUi.View {

    private const EDGE_RADIUS_M = 200.0;
    private const DEPOT_RED = 0xE5202E;

    private var _timer as Timer.Timer?;

    function initialize() {
        View.initialize();
    }

    function onShow() as Void {
        Settings.applyTouch();
        var t = new Timer.Timer();
        t.start(method(:tick), 1000, true);
        _timer = t;
    }

    function onHide() as Void {
        var t = _timer;
        if (t != null) {
            t.stop();
        }
        _timer = null;
    }

    function tick() as Void {
        WatchUi.requestUpdate();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var cx = w / 2;
        var cy = h / 2;
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.13, Graphics.FONT_XTINY,
            WatchUi.loadResource(Rez.Strings.BinGuideTitle) as String,
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var here = GpsService.position();
        if (here == null) {
            centerText(dc, cx, cy, Rez.Strings.WaitingForGps, Graphics.COLOR_YELLOW);
            return;
        }
        var p = Bins.degrees(here);
        var heading = Heading.current();
        var target = Bins.target(p[0], p[1]);
        var depot = DepotStore.nearest(here, DepotStore.STATE_OPEN);

        // Edge markers for all bins within 200 m
        var ring = (w / 2 - 14).toFloat();
        var near = Bins.within(p[0], p[1], EDGE_RADIUS_M);
        for (var i = 0; i < near.size(); i++) {
            var b = near[i];
            var a = Bins.bearing(p[0], p[1], b) - heading;
            var x = (cx + ring * Math.sin(a)).toNumber();
            var y = (cy - ring * Math.cos(a)).toNumber();
            dc.setColor(kindColor(b.kind), Graphics.COLOR_TRANSPARENT);
            if (b.shownConfirmed()) {
                dc.fillCircle(x, y, 7);
            } else {
                dc.setPenWidth(3);
                dc.drawCircle(x, y, 6);
            }
            if (b == target) {
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
                dc.setPenWidth(2);
                dc.drawCircle(x, y, 10);
            }
        }

        // Edge markers for all open Sackdepots, drawn above the bins
        var open = DepotStore.inState(DepotStore.STATE_OPEN);
        for (var i = 0; i < open.size(); i++) {
            var a = GeoUtil.bearing(here, DepotStore.location(open[i])) - heading;
            var x = (cx + ring * Math.sin(a)).toNumber();
            var y = (cy - ring * Math.cos(a)).toNumber();
            dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(x, y, 10);
            dc.setColor(DEPOT_RED, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(x, y, 8);
        }

        var binLine = null;
        if (depot != null) {
            var loc = DepotStore.location(depot);
            Draw.arrow(dc, cx, (h * 0.46).toNumber(), (w * 0.17).toNumber(),
                GeoUtil.bearing(here, loc) - heading, DEPOT_RED);
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, h * 0.69, Graphics.FONT_LARGE, Format.shortDistance(GeoUtil.distance(here, loc)),
                Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            dc.setColor(DEPOT_RED, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, h * 0.8, Graphics.FONT_XTINY,
                WatchUi.loadResource(open.size() == 1 ? Rez.Strings.GuideDepot : Rez.Strings.GuideDepots) as String,
                Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            if (target != null) {
                binLine = Lang.format(WatchUi.loadResource(Rez.Strings.GuideBinDist) as String,
                    [Format.shortDistance(Bins.dist(p[0], p[1], target.lat, target.lon))]);
            }
        } else if (target == null) {
            centerText(dc, cx, cy, Rez.Strings.NoBinKnown, Graphics.COLOR_LT_GRAY);
        } else {
            var angle = Bins.bearing(p[0], p[1], target) - heading;
            Draw.arrow(dc, cx, (h * 0.46).toNumber(), (w * 0.17).toNumber(), angle, kindColor(target.kind));
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, h * 0.69, Graphics.FONT_LARGE,
                Format.shortDistance(Bins.dist(p[0], p[1], target.lat, target.lon)),
                Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, h * 0.8, Graphics.FONT_XTINY, BinActions.label(target),
                Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }

        // Bottom line: what LAP does now ("LAP: Entsorgen") wins over the rest.
        if (LapAction.drawHint(dc, h * 0.89)) {
            return;
        }

        // OSM status, subtle
        var status = null;
        if (!Consent.online()) {
            status = Rez.Strings.OnlineOffShort;
        } else if (OsmLoader.status == OsmLoader.STATUS_LOADING) {
            status = Rez.Strings.OsmLoading;
        } else if (OsmLoader.status == OsmLoader.STATUS_OFFLINE) {
            status = Rez.Strings.OsmOffline;
        }
        if (status == null && binLine != null) {
            dc.setColor(kindColor((target as Bin).kind), Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, h * 0.89, Graphics.FONT_XTINY, binLine,
                Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }
        if (status != null) {
            var text = WatchUi.loadResource(status) as String;
            if (OsmLoader.status == OsmLoader.STATUS_OFFLINE && OsmLoader.lastCode != 0) {
                text += " (" + OsmLoader.lastCode.toString() + ")";
            }
            dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, h * 0.89, Graphics.FONT_XTINY, text,
                Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }
    }

    private function centerText(dc as Graphics.Dc, cx as Number, cy as Number, text as ResourceId,
            color as Graphics.ColorType) as Void {
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, cy, Graphics.FONT_SMALL, WatchUi.loadResource(text) as String,
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    static function kindColor(kind as Number) as Graphics.ColorType {
        return kind == Bins.KIND_DOG ? 0x0090D0 : Graphics.COLOR_GREEN;
    }
}
