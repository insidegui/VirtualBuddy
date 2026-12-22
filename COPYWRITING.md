# Writing for VirtualBuddy

Use the `write-apple-platform-copy` skill if available. Consult its Apple Style Guide for U.S. English, Apple terminology, and platform conventions. Check the actual VirtualBuddy interface and implementation for names, behavior, and requirements.

## Write for the task

Picture the person reading the message. Someone closing a window needs to know what happens to unsaved work. An administrator configuring service tunnels needs to know which connections a restriction blocks. Use familiar technical terms when they make the answer more precise.

Address the reader as “you.” Use direct verbs and natural contractions. Skip “simply,” “just,” and “in order to.” If a step seems difficult to explain, check whether you’ve left out a prerequisite.

Make it clear where the action happens. Use “on your Mac” for the host and “in the virtual machine” for the guest. In longer guides, introduce “virtual machine (VM)” and define host and guest when the distinction matters. VirtualBuddy runs on the Mac. VirtualBuddyGuest runs in the guest.

## UI copy

Read each dialog as a whole. In a confirmation dialog, ask the question in the title and name the actions on the buttons. Use the message to explain any consequences the reader can’t infer from those labels.

- “Save or shut down?” with **Save State** and **Shut Down** tells people what they can do. “Close now. Continue later.” suggests only one outcome.
- Be specific about data loss. **Reset to Base Image** discards changes to the boot disk and any saved session. **Remove from Library** leaves the files in place.
- When something goes wrong, tell the reader how to recover. “You can only resume this session on the Mac where you saved it.”

Match nearby controls’ capitalization. Check that labels fit and make sense with VoiceOver. Don’t rely on color or position alone to identify a control. Don’t allow a single word to fall into a newline in UI copy, tweak the text so that it doesn’t happen.

## Documentation

Start with what the reader wants to do. Put prerequisites before the steps they affect, especially when the Mac and guest need different versions of macOS. Use numbered steps when order matters and tables when readers need to compare choices.

Match the wording and capitalization of onscreen controls. Click a button, choose a menu command, select a file, and press a key. For example, “Control-click the external VM in the library and choose **Remove from Library**.”

Keep commands, flags, preference keys, and paths exact. Show the syntax a reader needs. For instance, explain that `vbctl tunnel add` takes the listening address first, then the service address. Follow it with a working example such as `vbctl tunnel add Sequoia host:8080 guest:3000`. Check examples against the current tool and verify links and heading anchors.

## Before you finish

Read the copy in context. Cut introductions that announce the next sentence, repeated conclusions, and headings that add no information. Watch for a string of identical sentence openings, forced contrasts, or lists padded to three items. Keep qualifications that affect compatibility, permissions, or data loss.

**Whenever you create or update documentation**, name the affected files in your final reply and remind the developer to review and polish the text, rewriting it in their own words before submitting it. Ask them to check the links and follow the changed instructions themselves. The [LLM Usage Policy](LLM_POLICY.md) applies even if an agent wrote the original draft. Keep this reminder in your reply, out of the published documentation.
