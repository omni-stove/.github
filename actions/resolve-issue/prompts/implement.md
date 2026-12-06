Implement the feature in issue #{ISSUE} "{TITLE}" at production quality: real DB/API calls, error handling, migrations and tests where they apply.

<issue_body>
{BODY}
</issue_body>

Review the prototype PR's code first if the issue references one.

If the current code already covers everything the issue asks for, or a decision or change made it unnecessary, change nothing, give the reason for each item in `message` and set `nothing_to_do` to true. An item that needs something CI does not have (launching an editor or app, a real device, a login to an outside service) counts as done: do not list it in `unimplemented`. An item CI could do but you could not is not done: list it in `unimplemented` and leave `nothing_to_do` false.
