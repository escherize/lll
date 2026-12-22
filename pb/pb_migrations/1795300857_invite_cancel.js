migrate((app) => {
  const invites = app.findCollectionByNameOrId('invites');
  invites.fields.add(new DateField({name: 'cancelled', hidden: true}));
  app.save(invites);
}, (app) => {
  const invites = app.findCollectionByNameOrId('invites');
  // Older servers honor expiry. Preserve cancellation when removing the field.
  app.db().newQuery("UPDATE invites SET expires = cancelled WHERE cancelled != '' AND expires > cancelled").execute();
  invites.fields.removeByName('cancelled');
  app.save(invites);
});
