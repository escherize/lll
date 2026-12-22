migrate((app) => {
  const invites = app.findCollectionByNameOrId('invites');
  invites.fields.add(new DateField({name: 'cancelled', hidden: true}));
  app.save(invites);
}, (app) => {
  const invites = app.findCollectionByNameOrId('invites');
  invites.fields.removeByName('cancelled');
  app.save(invites);
});
