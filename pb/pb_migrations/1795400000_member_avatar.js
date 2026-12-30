/// <reference path="../pb_data/types.d.ts" />

// A member's profile picture: one raster image, at most 1 MB. The board
// draws the 64x64 thumbnail in place of the member's initials.
//
// SVG is refused: it can carry script. The file is protected, as issue
// attachments are: reading it takes a file token of a member who may read
// this record. The board fetches it for its viewer (GET /avatar).
//
// Only the member itself changes its picture: gopb enforces that
// (registerMemberAvatar), because the update rule lets a full member edit
// other members and cannot name the "avatar+" and "avatar-" body keys.
migrate(
  (app) => {
    const members = app.findCollectionByNameOrId("members");
    members.fields.add(new FileField({
      name: "avatar",
      maxSelect: 1,
      maxSize: 1024 * 1024,
      mimeTypes: ["image/png", "image/jpeg", "image/gif", "image/webp"],
      thumbs: ["64x64"],
      protected: true,
    }));
    app.save(members);
  },
  (app) => {
    const members = app.findCollectionByNameOrId("members");
    members.fields.removeByName("avatar");
    app.save(members);
  },
);
