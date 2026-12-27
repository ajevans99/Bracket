# 0013: Summary and X-ray

## Context

Text and the tree both show a document one value at a time. That doesn't answer what people open an
unfamiliar file to find out: what's in these thousands of items, and are any of them odd?

A schema answers what's allowed, but it was in another pane. Filling in an object meant going back and forth
between the two.

## Decision

**The summary** lays the items of each array on top of each other, like a long exposure.

- Values are grouped by place, such as `orders[].total`. There are few places however many items there
  are, so 100 MB can fit on one screen.
- An object with many keys can be a lookup table, such as the packages in a lock file. Its keys are data, so
  its values are laid on top of each other too. Bracket decides that from the values: whether similar
  objects have the same keys, or whether what's in this one is all alike.
- A dozen values from all over the document are drawn on top of each other. What they share is sharp, and
  the rest is a blur. When there are only a few different values, it shows how much of the whole each is.
- What stands out is called unusual and not a problem, and is never red or orange. Only a schema can say
  that something's wrong. To be listed, at most √n ÷ 4 of n values can be like it: 1 of 16, 2 of 100, or 25
  of 10,000. Nearly all the others have to be alike. A value that's one of a few, such as a status, is also
  listed when it's a letter away from one that's more common.
- Unusual values are in the sidebar, so you can step through them the way you do problems.
- It's worked out the first time someone asks for it. Until then, a document costs nothing extra.

**X-ray** shows the schema through the tree instead of beside it.

- While ⌥ is held, each row shows what's allowed instead of its value, and keys that aren't there appear at
  the end of their object: a dozen at first, and any that are required. The first row in view stays where it
  is, so letting go puts everything back.
- With `oneOf` or `anyOf`, a row names all the choices until the document is validated. After that, it shows
  the one that the value fits.
- It can be kept on, and a banner says that it is. On every platform there's also a button: hold it for a
  look, or click it to keep X-ray on.
- A key that's added starts with the schema's default, or the first of its choices, or an empty value of its
  type.

Considered and not chosen:

- **A table.** It suits a flat array, but most documents have objects in their items, and lists in those.
- **A graph.** One of a real document is too big to read.
- **Listing unusual values with problems.** Documents with nothing wrong would look like they had errors,
  which [0007](0007-colors-and-meaning.md) avoids.

## Consequences

- What's unusual is a guess from what's common. It can miss a mistake, and point out something that's fine.
  In fewer than 16 items, only a value that's a letter off is listed.
- The dozen values that are drawn can look more alike than all of them are. The counts beside them, and in
  the inspector, are of every value, up to 10,000 different ones.
- A summary shows the first 5,000 places. The status bar, which iPhone doesn't have, says when there are
  more.
- With Increase Contrast on, one of the values is shown instead of a blur.
