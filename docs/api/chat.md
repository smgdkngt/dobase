# Chat

## Messages

`GET /tools/:tool_id/chat` returns the latest 50 messages, oldest first (the
same page the chat's own page starts with, which reads further back as you
scroll up):

```json
{
  "tool": { "id": 2, "name": "Team Chat", "type": "chat", "url": "...", "created_at": "...", "updated_at": "..." },
  "url": "https://dobase.example.com/tools/2/chat",
  "messages": [
    {
      "id": 19,
      "body": "Reply to a long one",
      "body_html": "<p>Reply to a long one</p>",
      "user": { "id": 1, "name": "Sophie Chen", "email_address": "sophie@moonshot-snacks.com" },
      "via": null,
      "agent": false,
      "reply_to": {
        "id": 13,
        "user_name": "Jake Thompson",
        "preview": "I deployed the store to staging btw. Everything works except the checkout — turns out Stripe does..."
      },
      "files": [],
      "reactions": [
        { "emoji": "👍", "count": 2, "users": [{ "id": 1, "name": "Sophie Chen", "email_address": "sophie@moonshot-snacks.com" }, { "id": 3, "name": "Jake Thompson", "email_address": "jake@moonshot-snacks.com" }] }
      ],
      "edited_at": null,
      "created_at": "..."
    },
    {
      "id": 20,
      "body": "With a file",
      "body_html": "<p>With a file</p>",
      "user": { "id": 1, "name": "Sophie Chen", "email_address": "sophie@moonshot-snacks.com" },
      "via": "Claude",
      "agent": true,
      "reply_to": null,
      "files": [
        { "filename": "notes.txt", "content_type": "text/plain", "byte_size": 18, "download_url": "..." }
      ],
      "reactions": [],
      "edited_at": null,
      "created_at": "..."
    }
  ],
  "has_more": true,
  "has_newer": false
}
```

- `limit` sets how many messages you get, up to 200.
- `has_more` is true when there are older messages. To page back, pass the
  first message's id as `before`: `GET /tools/2/chat?before=19`.
- `has_newer` is false here; see [around one message](#around-one-message).
- `via` is the name of the access token that posted the message, and `agent`
  whether it posted as itself on the user's behalf (see
  [Authentication](README.md#authentication)). `reply_to.user_name` is then the
  token's name.
- `reply_to` is the message this one answers, with a short plain-text preview,
  or `null`.
- `reactions` are the emoji on the message, in the order they were first
  used, each with the people who put it there.
- `edited_at` is set once a message has been edited.
- `download_url` downloads the file with your token (or a signed-in session), and
  only for someone in the chat: it answers with a redirect to the file itself, a
  storage link that lasts five minutes. A file's `preview_url` gives what can be
  read out of it (see [Files](files.md#what-is-in-a-file)).

### Around one message

`GET /tools/:tool_id/chat?message=19` returns the messages around message 19
instead of the latest: up to 25 before it, the message itself, and after it as
far as the newest, up to 200. `has_more` says there are older messages than the
first, and `has_newer` that there are newer ones than the last (without
`message`, `has_newer` is always false). A message that isn't in this chat (or no
longer exists) gives the latest messages. In the browser that address opens the
chat on that message and lights it up; it is what a mention, a search hit and a
message's "Copy link" lead to.

Reading the chat doesn't mark it read. [Mark it read](#mark-as-read) when you
have dealt with the messages.

## One message

`GET /tools/:tool_id/chat/messages/:id` returns a single message, in the same
shape as the ones in the list above.

## Send a message

`POST /tools/:tool_id/chat/messages` with:

```json
{ "message": { "body": "<p>Standup moved to <strong>3pm</strong></p>", "reply_to_id": 15 } }
```

`reply_to_id` is optional and must be a message in the same chat. Pass
`"body_format": "markdown"` to send Markdown instead of HTML. Returns `201`
and the message, and notifies the other people in the chat.

To attach files, send `multipart/form-data` instead, with `message[body]` and
a `message[files][]` field per file. The body may be empty when there are
files. A message takes up to 10 files of at most 50 MB each: images, PDFs,
office documents, plain text, CSV, Markdown, zip archives, audio and video.

## Edit a message

`PATCH /tools/:tool_id/chat/messages/:id` with `{"message": {"body": "<p>Standup moved to 4pm</p>"}}`
(or `"body_format": "markdown"`)
returns the message. Leaving `body` out leaves the text as it was, and a
request with no `message` at all answers `400`. You can only edit your own
messages; other messages answer `403`.

## Delete a message

`DELETE /tools/:tool_id/chat/messages/:id` returns `204`. You can delete your
own messages, and owners can delete anyone's.

## React to a message

`POST /tools/:tool_id/chat/messages/:id/reactions` with `{"emoji": "👍"}` puts
your emoji on the message and returns `201` with the message. Doing it twice
changes nothing. The emoji on offer are 👍 ❤️ 😂 🎉 😮 🙏 👀 ✅; anything else
answers `422`.

`DELETE /tools/:tool_id/chat/messages/:id/reactions/:emoji` (the emoji
URL-encoded) takes yours off again and returns the message. Everyone else's
stay.

## Mark as read

`POST /tools/:tool_id/chat/read` marks the chat read up to its latest message,
for you, and returns:

```json
{ "last_read_message_id": 19, "last_read_at": "2026-09-14T15:47:13.519Z" }
```
