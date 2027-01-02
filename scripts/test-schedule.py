import datetime as dt
import json
import runpy
import unittest
from pathlib import Path
from unittest.mock import Mock, call

root = Path(__file__).resolve().parents[1]
schedule = json.loads((root / "deploy/schedule.example.json").read_text())
module = runpy.run_path(str(root / "scripts/station-schedule.py"))
instant = dt.datetime(2026, 1, 1, 10, tzinfo=dt.timezone.utc)


class ScheduleTest(unittest.TestCase):
    def test_boundary_and_midnight(self):
        self.assertEqual(module["current"](schedule, instant)[1], "18:00")
        self.assertEqual(module["current"](schedule, instant + dt.timedelta(hours=7))[1], "22:00")

    def test_apply_retains_order_and_targets_the_named_playlist(self):
        request = Mock(side_effect=[{"order": "shuffle", "entries": []}, {"tracks": 1}, {}])
        module["reconcile"](schedule, instant, request, True)
        draft = {"entries": [{"type": "genre", "value": "Jazz"}], "order": "shuffle"}
        self.assertEqual(request.call_args_list, [
            call("GET", "/playlists/radio"),
            call("POST", "/playlists/preview", draft),
            call("PUT", "/playlists/radio", {"name": "radio", **draft})])

    def test_preview_and_empty_selection_never_write(self):
        for count in [0, 1]:
            request = Mock(side_effect=[{"order": "sorted", "entries": []}, {"tracks": count}])
            if count:
                module["reconcile"](schedule, instant, request)
            else:
                with self.assertRaises(ValueError):
                    module["reconcile"](schedule, instant, request, True)
            self.assertEqual(request.call_count, 2)
            self.assertEqual(request.call_args.args[:2], ("POST", "/playlists/preview"))

    def test_order_only_change_is_previewed_before_apply(self):
        slot = dict(schedule["daily"][1], order="sorted")
        draft = dict(schedule, daily=[slot])
        previous = {"order": "shuffle", "entries": slot["entries"]}
        selection = dict(previous, order="sorted")
        for count in [0, 1]:
            request = Mock(side_effect=[previous, {"tracks": count}, {}])
            expected = [call("GET", "/playlists/radio"), call("POST", "/playlists/preview", selection)]
            if count:
                module["reconcile"](draft, instant, request, True)
                expected.append(call("PUT", "/playlists/radio", dict(selection, name="radio")))
            else:
                with self.assertRaises(ValueError):
                    module["reconcile"](draft, instant, request, True)
            self.assertEqual(request.call_args_list, expected)

    def test_repeated_run_is_read_only(self):
        request = Mock(return_value={"entries": schedule["daily"][1]["entries"]})
        module["reconcile"](schedule, instant, request, True)
        request.assert_called_once_with("GET", "/playlists/radio")


if __name__ == "__main__":
    unittest.main()
