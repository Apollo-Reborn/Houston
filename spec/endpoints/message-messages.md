# `/message/messages.json`, `/message/sent.json`

Private messages. **Not translated.**

Reddit replaced private messages with chat, which runs on a Matrix server (`matrix.redditspace.com`, the standard Matrix client API), not GraphQL. For an account that uses chat, legacy `messages.json` and `sent.json` already return empty listings (`inbox/replay-desktop-web/expected/message-messages.json`, `message-sent.json`), so a translation would have nothing to translate.

Houston declines both, and the tweak keeps the `.json` route. Showing chats in Apollo would be a separate feature of the tweak (a direct operation, not a legacy translation), with its own spec once a Matrix capture exists.
