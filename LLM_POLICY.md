# LLM Usage Policy

I use coding agents to help me develop VirtualBuddy, and you're welcome to use them too. That includes writing new code, tests, as well as updating what's already there. Documentation can be written with the help of agents, but I expect you to use it as a guide to rewrite it in your own words.

**I hold all contributions to an extremely high standard, regardless of how much or how little help you get from a coding agent.** You are the one responsible for everything you submit. Contributions that add significant maintenance overhead will be rejected.

Fully automated pull requests with LLM-generated descriptions are not allowed. Take the time to write the pull request description yourself and explain the changes in your own words.

## Keep pull requests small and self-contained

A pull request should address a single problem and include what’s needed to review and test the changes. Unrelated cleanup, formatting changes, or refactoring should be left out. Pull requests that only reformat or refactor code will be rejected. If your agent gets excited and fixes an unrelated bug along the way, submit that as a separate pull request.

## Review and test the changes yourself

Before opening a pull request or pushing an update, **read the entire diff and personally test everything you or your agent has changed**.

- Make sure you understand what each change does and can explain why it's needed. Remove anything you can't justify.
- Run the relevant tests yourself and manuall test the affected workflows in VirtualBuddy. For a bug fix, reproduce the problem first, then repeat the same steps with your fix in place.
- For documentation changes, check the links and follow any instructions added or changed.

An agent can help you with review and testing, but an agent’s report that the build succeeded or the tests passed is never enough on its own.

## Take extra care with UI changes

In my experience, today's coding agents are particularly bad at designing user interfaces for macOS. Changes are expected to maintain consistency with the look and feel of the rest of VirtualBuddy. Look at how the app handles similar interactions and reuse existing UI components wherever they fit instead of reimplementing things from scratch.

If your contribution changes UI, **you must manually test it yourself on every version of macOS that VirtualBuddy supports**. Try the affected workflows on different display sizes, check how components react to windows being resized, and how layouts adapt to different content.

VirtualBuddy can’t run macOS virtual machines when the app itself is being run inside a virtual machine, but you can still run the app in a virtual machine with a different version of macOS to test UI components.

## Write your own pull requests and comments

Open the pull request yourself. Explain what changed, why, and how you tested it, in your own words.

**Write your own pull request titles and descriptions, discussion posts, and all comments and replies.** Don't have an agent post on your behalf. Don't use LLM-generated text for these messages.
