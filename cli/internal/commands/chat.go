package commands

import (
	"fmt"
	"strconv"
	"strings"

	"github.com/smgdkngt/dobase/cli/internal/api"
	. "github.com/smgdkngt/dobase/cli/internal/command"
)

// reactions are the emoji the app offers; anything else is refused.
var reactions = []string{"👍", "❤️", "😂", "🎉", "😮", "🙏", "👀", "✅"}

func chat() []*Definition {
	return []*Definition{
		New("chat list", "Show the latest messages in a chat, oldest first (doesn't mark it read)", []string{"TOOL"},
			[]Flag{
				F("limit", "N", "Number of messages (default 50, max 200)"),
				F("before", "ID", "Only messages older than this message, to page back"),
			}, listChat),
		New("chat post", "Send a message to a chat: text, files, or both", []string{"TOOL", "[TEXT]"},
			[]Flag{
				Switch("html", "TEXT is HTML"),
				Switch("markdown", "TEXT is Markdown"),
				F("reply-to", "ID", "Reply to this message"),
				Each("attach", "PATH", "Attach this file; repeat for more (10 files, 50 MB each)"),
			}, postChat),
		New("chat edit", "Change the text of one of your messages", []string{"TOOL/MESSAGE", "TEXT"},
			[]Flag{Switch("html", "TEXT is HTML"), Switch("markdown", "TEXT is Markdown")}, editChat),
		New("chat delete", "Delete a message (your own, or anyone's if you own the chat)", []string{"TOOL/MESSAGE"}, nil, deleteChat),
		New("chat react", fmt.Sprintf("Put an emoji on a message, or take yours off (%s)", strings.Join(reactions, " ")),
			[]string{"TOOL/MESSAGE", "EMOJI"}, []Flag{Switch("remove", "Take your emoji off instead")}, reactChat),
		New("chat read", "Mark a chat as read up to its latest message", []string{"TOOL"}, nil, readChat),
	}
}

func listChat(ctx *Ctx, args *Args) error {
	tool, err := ctx.Tool(args.At(0), "chat")
	if err != nil {
		return err
	}
	limit, hasLimit := args.Flag("limit")
	before := ""
	if value, ok := args.Flag("before"); ok {
		if before, err = messageID(value); err != nil {
			return err
		}
	}
	chat, err := ctx.Call("chat_list", toolArgs("tool_id", tool.Get("id"), "limit", limitArg(limit, 200), "before", idArg(before)))
	if err != nil {
		return err
	}

	return ctx.Output(chat, func() error {
		messages := chat.Get("messages").Items()
		ctx.Sayf("%s (chat %s) %s", tool.Get("name").S(), tool.Get("id").S(), chat.Get("url").S())
		if len(messages) == 0 {
			ctx.Say("  (no messages)")
		}
		if chat.Get("has_more").Truthy() {
			oldest := ""
			if len(messages) > 0 {
				oldest = messages[0].Get("id").S()
			}
			ctx.Sayf("  Older messages: dobase chat list %s --before %s%s", tool.Get("id").S(), oldest, If(hasLimit, " --limit "+limit))
		}

		for _, message := range messages {
			ctx.Blank()
			ctx.Sayf("%s · %s%s [message %s/%s]", Poster(message, "Former member"), Moment(message.Get("created_at")),
				If(message.Get("edited_at").Truthy(), " (edited)"), tool.Get("id").S(), message.Get("id").S())
			if message.Get("reply_to").Truthy() {
				ctx.Sayf("  > %s: %s", message.Get("reply_to", "user_name").S(), message.Get("reply_to", "preview").S())
			}
			// A message of files alone has no text
			if body := message.Get("body").S(); !isBlank(body) {
				ctx.Paragraph(body, 2)
			}
			for _, file := range message.Get("files").Items() {
				ctx.Sayf("  File: %s (%s) %s", file.Get("filename").S(), Bytes(file.Get("byte_size")), file.Get("download_url").S())
			}
			var list []string
			for _, reaction := range message.Get("reactions").Items() {
				var names []string
				for _, user := range reaction.Get("users").Items() {
					names = append(names, user.Get("name").S())
				}
				list = append(list, reaction.Get("emoji").S()+" "+strings.Join(names, ", "))
			}
			if len(list) > 0 {
				ctx.Say("  Reactions: " + strings.Join(list, " · "))
			}
		}
		return nil
	})
}

func postChat(ctx *Ctx, args *Args) error {
	tool, err := ctx.Tool(args.At(0), "chat")
	if err != nil {
		return err
	}
	var replyTo any
	if value, ok := args.Flag("reply-to"); ok {
		if replyTo, err = messageID(value); err != nil {
			return err
		}
	}
	files, err := filesToAttach(args, "message[files][]")
	if err != nil {
		return err
	}
	if len(args.Positional) < 2 && len(files) == 0 {
		return api.Usagef("Give the TEXT of the message, a file with --attach, or both.")
	}
	body, formatKey, err := richTextArgs(ctx, args.Get(1), args.On("html"), args.On("markdown"))
	if err != nil {
		return err
	}

	path := fmt.Sprintf("/tools/%s/chat/messages", tool.Get("id").S())
	var message api.Value
	if len(files) > 0 {
		message, err = postChatFiles(ctx, path, body, formatKey, replyTo, files)
	} else {
		reply, _ := replyTo.(string)
		message, err = ctx.Call("chat_post", toolArgs("tool_id", tool.Get("id"), "text", body, formatKey, true, "reply_to_id", idArg(reply)))
	}
	if err != nil {
		return err
	}
	return ctx.Output(message, func() error {
		attached := int64(len(message.Get("files").Items()))
		ctx.Sayf("Posted message %s/%s to %s%s.", tool.Get("id").S(), message.Get("id").S(), tool.Get("name").S(),
			If(attached > 0, " with "+Count(attached, "file")))
		return nil
	})
}

// postChatFiles sends a message with files on it, which takes a form instead
// of JSON: the text, what it replies to and the files go in one request.
func postChatFiles(ctx *Ctx, path, body, formatKey string, replyTo any, files []api.FilePart) (api.Value, error) {
	server, err := ctx.API()
	if err != nil {
		return api.Null, err
	}
	var fields []api.Param
	if !isBlank(body) {
		fields = append(fields, api.Param{Name: "message[body]", Value: body})
		if formatKey == "markdown" {
			fields = append(fields, api.Param{Name: "message[body_format]", Value: "markdown"})
		}
	}
	if id, ok := replyTo.(string); ok {
		fields = append(fields, api.Param{Name: "message[reply_to_id]", Value: id})
	}
	return server.Upload(path, files, fields)
}

func editChat(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "chat", "message")
	if err != nil {
		return err
	}
	body, formatKey, err := richTextArgs(ctx, args.At(1), args.On("html"), args.On("markdown"))
	if err != nil {
		return err
	}
	message, err := ctx.Call("chat_edit", toolArgs("tool_id", tool.Get("id"), "message_id", id, "text", body, formatKey, true))
	if err != nil {
		return err
	}
	return ctx.Output(message, func() error {
		ctx.Sayf("Edited message %s/%s.", tool.Get("id").S(), message.Get("id").S())
		return nil
	})
}

func deleteChat(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "chat", "message")
	if err != nil {
		return err
	}
	if _, err := ctx.Call("chat_delete", toolArgs("tool_id", tool.Get("id"), "message_id", id, "confirm", true)); err != nil {
		return err
	}
	return ctx.Output(api.Null, func() error {
		ctx.Sayf("Deleted message %s/%d.", tool.Get("id").S(), id)
		return nil
	})
}

func reactChat(ctx *Ctx, args *Args) error {
	tool, id, err := ctx.ToolAndID(args.At(0), "chat", "message")
	if err != nil {
		return err
	}
	emoji, remove := args.At(1), args.On("remove")
	message, err := ctx.Call("chat_react", toolArgs("tool_id", tool.Get("id"), "message_id", id, "emoji", emoji, "remove", remove))
	if err != nil {
		return err
	}
	return ctx.Output(message, func() error {
		action := "Put " + emoji + " on"
		if remove {
			action = "Took " + emoji + " off"
		}
		ctx.Sayf("%s message %s/%d.", action, tool.Get("id").S(), id)
		return nil
	})
}

func readChat(ctx *Ctx, args *Args) error {
	tool, err := ctx.Tool(args.At(0), "chat")
	if err != nil {
		return err
	}
	receipt, err := ctx.Call("chat_read", toolArgs("tool_id", tool.Get("id")))
	if err != nil {
		return err
	}
	return ctx.Output(receipt, func() error {
		ctx.Sayf("Marked %s as read.", tool.Get("name").S())
		return nil
	})
}

// messageID is a message id, or a TOOL/MESSAGE reference as printed by `chat list`.
func messageID(value string) (string, error) {
	id := value[strings.LastIndex(value, "/")+1:]
	if !IsDigits(id) {
		return "", api.Usagef("Expected a message id like 104, got %s.", Quoted(value))
	}
	return id, nil
}

// idArg is an id the CLI checked to be digits, as a number; "" is none.
func idArg(id string) any {
	n, err := strconv.ParseInt(id, 10, 64)
	if err != nil {
		return nil
	}
	return n
}

func isBlank(text string) bool { return strings.TrimSpace(text) == "" }
