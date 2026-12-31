# A carousel, and messages of a chat

New in 0.6.0: the public types `PushPicture`, `PushConversation` and `PushNotificationContentExtension`.

## What comes

Under `push`, next to `image` and `buttons`:

- `carousel`: 2 to 5 of `{image, title?, url?}`. One that is wrong is left out, and fewer than 2 are none.
- `conversation`: `{id, title?, isGroup?, sender: {id, name, image?}}`. Without an id or a sender with a name it is none.

Pictures are `https`. A link is one that the guide lets. A text is cut at 256.

## The carousel

- A notification draws nothing of its own without a content extension, which the system chooses by the category. So there is one
  category for all, `push.carousel`, and the extension puts the buttons of each message when it opens.
- A category that nobody draws would lose the buttons. The service extension looks at the `Info.plist` of the extensions next to it, and
  gives the category only when one of them has it.
- The system tells the app that the notification was tapped, and not where. The extension leaves the id of the message and the number of the picture
  in the shared keychain, which needs no other capability. The app reads it once, and takes it only for that message and for 10 minutes.
- The pictures come one at a time and at the size that they show, since an extension has little memory.

## A message of a chat

- The service extension makes an `INSendMessageIntent`, donates it as incoming, and updates the content with it. If the time runs
  out before the photo comes, it goes without the photo.
- It is donated under a group of its own, so that a logout or an erasure deletes those of the SDK and none of the app's.

## With what is there already

An older SDK shows `image`, or the title and the body: the platform sends both always. An older platform sends neither field.

## Gaps

- The opening that is counted does not say which picture it was.
- A group shows the photo of who writes: the message has none of the group.
- How the system draws a group, and the carousel on each size of screen, has to be seen on a phone.
