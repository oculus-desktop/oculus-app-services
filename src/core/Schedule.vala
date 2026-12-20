/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* A schedule's entries: systemd calendar expressions, cron expressions (translated to calendar expressions) and
 * delays after sign-in or boot. */
namespace AppServices {
    public errordomain ScheduleError {
        INVALID
    }

    namespace Schedule {
        public const int MAX_ENTRIES = 32;
        public const int MAX_SCHEDULES = 32;

        private const string[] WEEKDAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
        private const string[] MONTHS = { "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct",
                                          "nov", "dec" };

        /* Refuses anything that could not safely go into a unit file. Whether systemd accepts a calendar expression,
         * and how often it fires, only systemd can say: the host asks it. */
        public void check (string[] on_calendar, string[] cron, string[] after_start) throws ScheduleError {
            if (on_calendar.length + cron.length + after_start.length > MAX_ENTRIES) {
                throw new ScheduleError.INVALID ("A schedule has at most %d entries".printf (MAX_ENTRIES));
            }
            foreach (unowned var expression in on_calendar) {
                if (!Regex.match_simple ("^[A-Za-z0-9*,./:~ _+-]{1,128}$", expression)) {
                    throw new ScheduleError.INVALID ("Not a calendar expression: %s".printf (expression));
                }
            }
            foreach (unowned var expression in cron) {
                from_cron (expression);
            }
            foreach (unowned var delay in after_start) {
                if (!Regex.match_simple ("^[0-9]{1,6}(s|min|h|d)$", delay)) {
                    throw new ScheduleError.INVALID ("Not a delay: %s".printf (delay));
                }
            }
        }

        /* The calendar expressions that fire when the cron expression would */
        public string[] from_cron (string expression) throws ScheduleError {
            var text = expression.strip ();
            switch (text) {
                case "@hourly":
                    text = "0 * * * *";
                    break;
                case "@daily":
                case "@midnight":
                    text = "0 0 * * *";
                    break;
                case "@weekly":
                    text = "0 0 * * 0";
                    break;
                case "@monthly":
                    text = "0 0 1 * *";
                    break;
                case "@yearly":
                case "@annually":
                    text = "0 0 1 1 *";
                    break;
            }
            string[] fields = {};
            foreach (unowned var field in text.split_set (" \t")) {
                if (field != "") {
                    fields += field;
                }
            }
            if (fields.length != 5) {
                throw new ScheduleError.INVALID ("A cron expression has five fields: %s".printf (expression));
            }

            var minutes = values (fields[0], 0, 59, {}, 0);
            var hours = values (fields[1], 0, 23, {}, 0);
            var days = values (fields[2], 1, 31, {}, 0);
            var months = values (fields[3], 1, 12, MONTHS, 1);
            var weekdays = values (fields[4], 0, 7, { "sun", "mon", "tue", "wed", "thu", "fri", "sat" }, 0);

            var time = "%s:%s:00".printf (join (hours, 24), join (minutes, 60));
            var month = join (months, 12);
            string[] names = {};
            for (var day = 0; day < 7; day++) {
                if (day in weekdays || (day == 0 && 7 in weekdays)) {
                    names += WEEKDAYS[day];
                }
            }
            var by_date = "*-%s-%s %s".printf (month, join (days, 31), time);
            var by_weekday = "%s *-%s-* %s".printf (string.joinv (",", names), month, time);

            // cron's rule: when neither day field starts with *, a day matching either one fires
            var dated = !fields[2].has_prefix ("*");
            var named = !fields[4].has_prefix ("*");
            if (dated && named) {
                return { by_date, by_weekday };
            }
            if (named) {
                return { by_weekday };
            }
            // A day field written as */n restricts too; with both of those, cron wants both to match
            if (names.length < 7) {
                return { "%s %s".printf (string.joinv (",", names), by_date) };
            }
            return { by_date };
        }

        private string join (int[] values, int all) {
            if (values.length == all) {
                return "*";
            }
            string[] parts = {};
            foreach (var value in values) {
                parts += "%02d".printf (value);
            }
            return string.joinv (",", parts);
        }

        private int[] values (string field, int min, int max, string[] names, int name_base)
            throws ScheduleError {
            var found = new bool[max + 1];
            foreach (unowned var item in field.split (",")) {
                var step_parts = item.split ("/");
                if (step_parts.length > 2) {
                    throw new ScheduleError.INVALID ("Bad cron field: %s".printf (field));
                }
                var step = step_parts.length == 2 ? number (step_parts[1], {}, 0) : 1;
                if (step < 1) {
                    throw new ScheduleError.INVALID ("Bad cron step: %s".printf (field));
                }
                int first, last;
                if (step_parts[0] == "*") {
                    first = min;
                    last = max;
                } else {
                    var range = step_parts[0].split ("-");
                    if (range.length > 2) {
                        throw new ScheduleError.INVALID ("Bad cron range: %s".printf (field));
                    }
                    first = number (range[0], names, name_base);
                    last = range.length == 2 ? number (range[1], names, name_base)
                                             : (step_parts.length == 2 ? max : first);
                }
                if (first < min || last > max || first > last) {
                    throw new ScheduleError.INVALID ("Cron value out of range: %s".printf (field));
                }
                for (var i = first; i <= last; i += step) {
                    found[i] = true;
                }
            }
            int[] result = {};
            for (var i = min; i <= max; i++) {
                if (found[i]) {
                    result += i;
                }
            }
            return result;
        }

        private int number (string text, string[] names, int name_base) throws ScheduleError {
            for (var i = 0; i < names.length; i++) {
                if (text.down () == names[i]) {
                    return i + name_base;
                }
            }
            if (!Regex.match_simple ("^[0-9]{1,2}$", text)) {
                throw new ScheduleError.INVALID ("Not a cron value: %s".printf (text));
            }
            return int.parse (text);
        }
    }

    public const int MINIMUM_SECONDS = 60;

    /* systemd says whether it understands each expression and how often it fires */
    public async void check_frequency (string[] on_calendar, string[] cron) throws Error {
        string[] expressions = on_calendar;
        foreach (unowned var line in cron) {
            foreach (unowned var expression in Schedule.from_cron (line)) {
                expressions += expression;
            }
        }
        foreach (unowned var expression in expressions) {
            string output;
            var status = yield run ({ "env", "LC_ALL=C", "TZ=UTC", "systemd-analyze", "calendar", "--iterations=5",
                                      "--base-time=2020-01-01", "--", expression }, out output);
            if (status != 0) {
                throw new ScheduleError.INVALID ("systemd does not understand %s".printf (expression));
            }
            int64 previous = 0;
            var pattern = new Regex ("(?:Next elapse|Iteration #[0-9]+): \\S+ (\\S+) (\\S+) UTC");
            MatchInfo match;
            pattern.match (output, 0, out match);
            while (match.matches ()) {
                var when = new DateTime.from_iso8601 ("%sT%sZ".printf (match.fetch (1), match.fetch (2)), null);
                if (when != null) {
                    if (previous != 0 && when.to_unix () - previous < MINIMUM_SECONDS) {
                        throw new ScheduleError.INVALID ("%s fires more than once a minute".printf (expression));
                    }
                    previous = when.to_unix ();
                }
                match.next ();
            }
        }
    }

    /* A schedule as it stands: the app's default, or what was set over it */
    public class Timing : Object {
        public string service;
        public string schedule;
        public string[] on_calendar = {};
        public string[] cron = {};
        public string[] after_start = {};
        public bool persistent = true;
        public bool enabled = false;
    }

    private string[] entries (KeyFile file, string group, string key) {
        try {
            return file.get_string_list (group, key);
        } catch (KeyFileError e) {
            return {};
        }
    }

    /* The schedules of the manifest's system (or user) services, with `saved` (groups service.schedule) over them */
    public Timing[] timings (Manifest manifest, KeyFile saved, bool system) {
        var found = new HashTable<string, Timing> (str_hash, str_equal);
        var order = new GenericArray<string> ();
        foreach (unowned var t in manifest.timers.data) {
            var name = t.service + "." + t.schedule;
            order.add (name);
            found[name] = new Timing () {
                service = t.service, schedule = t.schedule, on_calendar = t.on_calendar, cron = t.cron,
                after_start = t.after_start, persistent = t.persistent, enabled = t.enabled
            };
        }
        foreach (unowned var group in saved.get_groups ()) {
            var parts = group.split (".");
            if (parts.length != 2) {
                continue;
            }
            var fallback = found[group];
            if (fallback == null) {
                order.add (group);
            }
            try {
                if (saved.has_key (group, "Removed")) {
                    found.remove (group);
                    continue;
                }
                found[group] = new Timing () {
                    service = parts[0], schedule = parts[1], on_calendar = entries (saved, group, "OnCalendar"),
                    cron = entries (saved, group, "Cron"), after_start = entries (saved, group, "AfterStart"),
                    persistent = fallback == null || fallback.persistent,
                    enabled = saved.get_boolean (group, "Enabled")
                };
            } catch (KeyFileError e) {
                warning ("%s: %s", group, e.message);
            }
        }
        Timing[] result = {};
        foreach (unowned var name in order.data) {
            var timing = found[name];
            var service = timing != null ? manifest.service (timing.service) : null;
            if (service != null && service.system == system && service.has_activation ("timer")) {
                result += timing;
            }
        }
        return result;
    }
}
