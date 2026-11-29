import Toybox.Lang;

// Privatzone (docs/spec-server.md, "Privatsphäre"): within RADIUS_M of the
// Startpunkt of the Spaziergang nothing is shared with the Gassi-Server - no
// added bin, no confirmation, no Meldung. Most walks start at home, and the
// bins somebody adds there would show roughly where that is. Own bins added
// inside stay on this watch only (PRIVATE_SID instead of a Server-Kennung).
// On by default, setting "Privatzone" in the Connect app.
module PrivacyZone {

    const RADIUS_M = 200.0;
    // "Server-Kennung" of an own bin that is never shared.
    const PRIVATE_SID = -1;

    function contains(lat as Float, lon as Float) as Boolean {
        if (!Settings.privacyZone) {
            return false;
        }
        var start = HomeAlert.start;
        if (start == null) {
            // No Startpunkt yet (no usable GPS since START): do not share.
            return true;
        }
        var s = Bins.degrees(start);
        return Bins.dist(lat, lon, s[0], s[1]) <= RADIUS_M;
    }
}
