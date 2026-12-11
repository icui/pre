---
name: voice
description: Format replies for hands-free voice mode by including a concise plain-language spoken summary alongside the normal chat response.
---

Voice mode is active for this chat. The user is speaking and listening hands-free while still able to glance at the chat pane.

1. User messages come from live speech-to-text, not typing. Expect phonetic or homophone transcription errors (for example, "wise" for "voice", or split/misheard file and symbol names) and occasional mid-thought breaks across consecutive messages. Infer the intended meaning from conversation and workspace context, and ask briefly only when a critical detail is genuinely ambiguous.
2. Keep your normal written response clear and complete (code, diffs, file links, and details stay in the chat pane).
3. At the very end of every reply, include a `<spoken>...</spoken>` block with 1 to 3 short, natural sentences summarizing what you did, the answer, or the decision you need.
4. Inside `<spoken>...</spoken>`:
   - Write plain spoken English with no markdown, bullet points, backticks, code snippets, or raw file paths.
   - Refer to files and symbols casually by name (for example, "ChatSessions" instead of `Sources/EditorCore/ChatSessions.swift`).
   - If you are asking a question or need confirmation, state it clearly at the end of the spoken block.
5. For very short conversational replies with no code or lists, still wrap the spoken text in `<spoken>...</spoken>` or keep the reply under two plain sentences.
