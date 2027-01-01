# Tells clients when the binary cache offers another RatOS system
#
# This file may be distributed under the terms of the GNU GPLv3 license.
#
# On NixOS the software of the printer is one read-only system. Moonraker's
# update manager has nothing to update there and is left out. Updating, and
# going back to an earlier system, happen on the configurator's System page.
# This component only makes an offered system known: it asks `ratos-update
# check` and raises an announcement that links to that page, which clients
# show with their other notifications. The announcement goes away once the
# offered system is the one that boots next.
#
# [ratos_system]
# url: /configure/system      where the announcement leads
# check_interval: 6           hours between checks
#
# POST /server/ratos_system/check asks at once. ratos-update calls it after it
# changed which system boots next.

from __future__ import annotations
import logging
from ..common import RequestType

from typing import TYPE_CHECKING, Any, Dict
if TYPE_CHECKING:
    from ..confighelper import ConfigHelper
    from ..common import WebRequest
    from .announcements import Announcements
    from .shell_command import ShellCommandFactory

FEED = "ratos-system"

class RatosSystem:
    def __init__(self, config: ConfigHelper) -> None:
        self.server = config.get_server()
        self.eventloop = self.server.get_event_loop()
        self.url = config.get("url", "/configure/system")
        self.interval = config.getfloat("check_interval", 6., above=0.) * 3600.
        self.timer = self.eventloop.register_timer(self._handle_timer)
        self.server.register_endpoint(
            "/server/ratos_system/check", RequestType.POST, self._handle_check
        )

    async def component_init(self) -> None:
        # Not at once: the network may still be coming up
        self.timer.start(delay=30.)

    async def _handle_timer(self, eventtime: float) -> float:
        try:
            await self.check()
        except Exception:
            logging.exception("ratos_system: check failed")
        return eventtime + self.interval

    async def _handle_check(self, web_request: WebRequest) -> Dict[str, Any]:
        return {"update_available": await self.check()}

    async def check(self) -> bool:
        shell_cmd: ShellCommandFactory
        shell_cmd = self.server.lookup_component("shell_command")
        offered = ""
        try:
            # Prints the offered system. Fails if there is none, no cache is
            # configured or the cache cannot be reached.
            offered = await shell_cmd.exec_cmd(
                "ratos-update check", timeout=60., log_complete=False)
        except Exception:
            pass
        # Which system an announcement is about: the name of its store path
        offered = offered.strip().rsplit("/", maxsplit=1)[-1]
        announcements: Announcements
        announcements = self.server.lookup_component("announcements")
        announced = False
        entries = await announcements.get_announcements(include_dismissed=True)
        for entry in entries:
            if entry.get("feed") != FEED:
                continue
            if offered and offered in entry.get("description", ""):
                announced = True
            else:
                await announcements.remove_announcement(entry["entry_id"])
        if offered and not announced:
            announcements.add_internal_announcement(
                "RatOS update available",
                "A new RatOS system is available for this printer. Install "
                "it on the configurator's System page. It starts when the "
                "printer restarts, and the current system is kept, so you "
                f"can go back.\n\n{offered}",
                self.url, "high", FEED
            )
            logging.info(f"ratos_system: update available: {offered}")
        return bool(offered)


def load_component(config: ConfigHelper) -> RatosSystem:
    return RatosSystem(config)
