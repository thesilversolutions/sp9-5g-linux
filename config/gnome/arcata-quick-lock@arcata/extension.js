// On suspend GNOME Shell calls ScreenShield.lock(true). That slides the lock screen down and
// releases the "GNOME needs to lock the screen" sleep inhibitor only when the animations have
// completed. If the display stops drawing first (lid closed), they do not complete: logind
// runs into InhibitDelayMaxSec, sleeps anyway, and the desktop can show for a moment at wake.
//
// lock(false) is what GNOME Shell itself uses for logind's Lock signal: same lock, no
// animation, inhibitor released at once.
import {Extension, InjectionManager} from 'resource:///org/gnome/shell/extensions/extension.js';
import {ScreenShield} from 'resource:///org/gnome/shell/ui/screenShield.js';

export default class ArcataQuickLock extends Extension {
    enable() {
        this._injections = new InjectionManager();
        this._injections.overrideMethod(ScreenShield.prototype, 'lock', original => {
            return function (_animate) {
                original.call(this, false);
                console.log(`arcata-quick-lock: locked=${this.locked} active=${this.active}`);
            };
        });
    }

    // Also runs on the lock screen (see session-modes): being disabled in the middle of lock()
    // would only add work at the worst moment.
    disable() {
        this._injections.clear();
        this._injections = null;
    }
}
