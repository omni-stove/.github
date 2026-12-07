Implement the feature in issue #{ISSUE} "{TITLE}" at production quality: real DB/API calls, error handling, migrations and tests where they apply.

<issue_body>
{BODY}
</issue_body>

Review the prototype PR's code first if the issue references one.

If the current code already covers everything the issue asks for, or a decision or change made it unnecessary, change nothing, give the reason for each item in `message` and set `nothing_to_do` to true. An item that needs something this job does not have (running code, launching an editor or app, a real device, a login to an outside service) counts as done: do not list it in `unimplemented`. In an issue titled 残り作業, an item that needs another change to land first also counts as done. Any other item you could not do is not done: list it in `unimplemented` and leave `nothing_to_do` false.
