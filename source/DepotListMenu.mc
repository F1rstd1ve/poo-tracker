import Toybox.Lang;
import Toybox.Timer;
import Toybox.WatchUi;

// "Offene Sackdepots": every open depot with distance and age, and while there
// are at least two, "Alle löschen" as the last item. Selecting one asks whether
// to delete it. Like Garmin lists: after deleting, the list stays open (without
// that entry); when it is empty, it closes and the Aktionsmenü below is shown.
// Nothing is ever deleted automatically.
module DepotListMenu {

    var menu as WatchUi.Menu2? = null;
    var timer as Timer.Timer? = null;

    function open() as Void {
        var m = new WatchUi.Menu2({:title => Rez.Strings.OpenDepots});
        var here = GpsService.position();
        var list = DepotStore.inState(DepotStore.STATE_OPEN);
        for (var i = 0; i < list.size(); i++) {
            var depot = list[i];
            var label = here != null
                ? Format.shortDistance(GeoUtil.distance(here, DepotStore.location(depot)))
                : "?";
            m.addItem(new WatchUi.MenuItem(label, Format.age(DepotStore.age(depot)), DepotStore.id(depot), null));
        }
        menu = m;
        updateAllItem();
        WatchUi.pushView(m, new DepotListDelegate(), WatchUi.SLIDE_LEFT);
    }

    // "Alle löschen" as the last item while at least two depots are open.
    function updateAllItem() as Void {
        var m = menu;
        if (m == null) {
            return;
        }
        var n = DepotStore.countIn(DepotStore.STATE_OPEN);
        var idx = m.findItemById(:all);
        if (n >= 2) {
            if (idx < 0) {
                m.addItem(new WatchUi.MenuItem(Rez.Strings.DeleteAll, Format.bags(n), :all, null));
            } else {
                (m.getItem(idx) as WatchUi.MenuItem).setSubLabel(Format.bags(n));
            }
        } else if (idx >= 0) {
            m.deleteItem(idx);
        }
    }

    // Deletes the depots (called from the confirmation, which is still on top).
    function delete(ids as Array<Number>) as Void {
        var m = menu;
        for (var i = 0; i < ids.size(); i++) {
            DepotStore.removeById(ids[i]);
            ReturnAlarm.forget(ids[i]);
            if (m != null) {
                var idx = m.findItemById(ids[i]);
                if (idx >= 0) {
                    m.deleteItem(idx);
                }
            }
        }
        Pages.map().refreshDepots();
        WalkSession.updateFit();
        updateAllItem();
        ActionMenu.refreshDepots();
        Feedback.toast(Rez.Strings.DepotDeleted);
        if (DepotStore.countIn(DepotStore.STATE_OPEN) == 0) {
            // The confirmation closes itself after onResponse; close the empty
            // list right after that.
            var t = new Timer.Timer();
            t.start(new Lang.Method(DepotListMenu, :closeEmpty), 50, false);
            timer = t;
        }
    }

    function closeEmpty() as Void {
        timer = null;
        if (menu != null) {
            menu = null;
            WatchUi.popView(WatchUi.SLIDE_RIGHT);
        }
    }

    function closed() as Void {
        menu = null;
    }
}

class DepotListDelegate extends WatchUi.Menu2InputDelegate {

    function initialize() {
        Menu2InputDelegate.initialize();
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        var ids = [] as Array<Number>;
        var text;
        if (id == :all) {
            var list = DepotStore.inState(DepotStore.STATE_OPEN);
            for (var i = 0; i < list.size(); i++) {
                ids.add(DepotStore.id(list[i]));
            }
            text = Lang.format(WatchUi.loadResource(Rez.Strings.DeleteAllConfirm) as String, [ids.size()]);
        } else {
            ids.add(id as Number);
            text = WatchUi.loadResource(Rez.Strings.DeleteDepotConfirm) as String;
        }
        // The list stays below the confirmation.
        WatchUi.pushView(new WatchUi.Confirmation(text), new DeleteDepotDelegate(ids), WatchUi.SLIDE_IMMEDIATE);
    }

    function onBack() as Void {
        DepotListMenu.closed();
        WatchUi.popView(WatchUi.SLIDE_RIGHT);
    }
}

class DeleteDepotDelegate extends WatchUi.ConfirmationDelegate {

    private var _ids as Array<Number>;

    function initialize(ids as Array<Number>) {
        ConfirmationDelegate.initialize();
        _ids = ids;
    }

    function onResponse(response as WatchUi.Confirm) as Boolean {
        if (response == WatchUi.CONFIRM_YES) {
            DepotListMenu.delete(_ids);
        }
        return true;
    }
}
