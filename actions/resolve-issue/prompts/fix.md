Fix the bug in issue #{ISSUE} "{TITLE}":

<issue_body>
{BODY}
</issue_body>

If the current code no longer has the bug, or the reported behavior is intended, change nothing, give the reason with the code that shows it in `message` and set `nothing_to_do` to true. If you could not find the cause, could not reproduce the bug, or need something this job does not have (running code, a real device, a login to an outside service) to tell, the bug is not settled: change nothing, report what you checked in `message` and leave `nothing_to_do` false.
