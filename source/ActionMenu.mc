import Toybox.Lang;
import Toybox.WatchUi;

// Aktionsmenü opened by holding MENU (ADR 0005; LAP itself drops a bag).
// Context-dependent, the most likely action is on top and preselected:
//   30 s after a drop                   -> Ablegen rückgängig
//   30 s after an automatic "Entsorgt"  -> Entsorgen rückgängig
//   Rückweg-Alarm ausgelöst             -> Aufgehoben
//   Sack aufgehoben, nicht entsorgt     -> Entsorgt
//   otherwise                           -> Sack ablegen
// At the end: Touch an/aus (like the Garmin activity options) and the
// Startpunkt-Hinweis an/aus.
module ActionMenu {

    // The open Aktionsmenü (the depot list is shown on top of it).
    var current as WatchUi.Menu2? = null;

    function open() as Void {
        var menu = new WatchUi.Menu2({:title => Rez.Strings.MenuTitle});
        current = menu;

        var alarmCount = ReturnAlarm.triggeredDepots().size();
        var pickedCount = DepotStore.countIn(DepotStore.STATE_PICKED);
        var openCount = DepotStore.countIn(DepotStore.STATE_OPEN);

        if (DropBag.canUndo()) {
            menu.addItem(new WatchUi.MenuItem(Rez.Strings.UndoDrop, null, :undoDrop, null));
        }
        if (Disposal.canUndo()) {
            menu.addItem(new WatchUi.MenuItem(Rez.Strings.UndoDispose, null, :undo, null));
        }
        if (alarmCount > 0) {
            menu.addItem(new WatchUi.MenuItem(Rez.Strings.PickedUp, Format.bags(alarmCount), :pickUp, null));
        } else if (pickedCount > 0) {
            menu.addItem(new WatchUi.MenuItem(Rez.Strings.Disposed, Format.bags(pickedCount), :dispose, null));
        }
        menu.addItem(new WatchUi.MenuItem(Rez.Strings.DropBag, null, :dropBag, null));
        menu.addItem(new WatchUi.MenuItem(Rez.Strings.AddBin, null, :addBin, null));
        menu.addItem(new WatchUi.MenuItem(Rez.Strings.AddDogBin, null, :addDogBin, null));
        menu.addItem(new WatchUi.MenuItem(Rez.Strings.RemoveBin, null, :removeBin, null));
        if (openCount > 0) {
            menu.addItem(new WatchUi.MenuItem(Rez.Strings.OpenDepots, Format.bags(openCount), :openDepots, null));
        }
        if (Pages.isEnabled(Pages.MAP)) {
            menu.addItem(new WatchUi.MenuItem(Rez.Strings.BrowseMap, null, :browse, null));
        }
        // Like the Garmin activity options: touch on/off during the walk.
        menu.addItem(Settings.touchMenuItem());
        menu.addItem(HomeAlert.menuItem());

        WatchUi.pushView(menu, new ActionMenuDelegate(), WatchUi.SLIDE_UP);
    }

    // Depots were deleted in the list: update or drop "Offene Sackdepots".
    function refreshDepots() as Void {
        var menu = current;
        if (menu == null) {
            return;
        }
        var idx = menu.findItemById(:openDepots);
        if (idx < 0) {
            return;
        }
        var n = DepotStore.countIn(DepotStore.STATE_OPEN);
        if (n > 0) {
            (menu.getItem(idx) as WatchUi.MenuItem).setSubLabel(Format.bags(n));
        } else {
            menu.deleteItem(idx);
        }
    }
}

class ActionMenuDelegate extends WatchUi.Menu2InputDelegate {

    function initialize() {
        Menu2InputDelegate.initialize();
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        if (id == :touch) {
            // Toggles in place, the menu stays open.
            Settings.setTouch((item as WatchUi.ToggleMenuItem).isEnabled());
            return;
        }
        if (id == :homeAlert) {
            Settings.setHomeAlert((item as WatchUi.ToggleMenuItem).isEnabled());
            return;
        }
        if (id == :openDepots) {
            // On top of the menu: back from the list returns here.
            DepotListMenu.open();
            return;
        }
        ActionMenu.current = null;
        WatchUi.popView(WatchUi.SLIDE_DOWN);

        if (id == :undoDrop) {
            DropBag.undo();
        } else if (id == :undo) {
            Disposal.undo();
        } else if (id == :pickUp) {
            LapAction.pickUp();
        } else if (id == :dispose) {
            LapAction.dispose(false);
        } else if (id == :dropBag) {
            DropBag.start();
        } else if (id == :addBin) {
            BinActions.startAdd(Bins.KIND_GENERAL);
        } else if (id == :addDogBin) {
            BinActions.startAdd(Bins.KIND_DOG);
        } else if (id == :removeBin) {
            BinActions.openRemoveMenu();
        } else if (id == :browse) {
            if (Pages.goTo(Pages.MAP)) {
                Pages.map().enterBrowse();
            }
        }
    }
}
