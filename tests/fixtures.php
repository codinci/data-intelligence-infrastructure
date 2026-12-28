<?php

/**
 * @file
 * Smoke test fixtures. Run with `dr php:script`,
 * SMOKE_ACTION=create|status|restrict|restrict-slowly|resave|archive|delete.
 *
 * Everything is prefixed "smoke-", and only that is ever deleted.
 */

use Drupal\file\Entity\File;
use Drupal\node\Entity\Node;
use Drupal\user\Entity\User;

$manager = \Drupal::entityTypeManager();
if (getenv('SMOKE_ACTION') === 'status') {
  $node = $manager->getStorage('node')->load(getenv('SMOKE_NID'));
  echo $node->get('processing_status')->value;
  return;
}
if (getenv('SMOKE_ACTION') === 'resave') {
  // What the bulk action "Save content" does with the live revision.
  $node = $manager->getStorage('node')->load(getenv('SMOKE_NID'));
  echo $node->get('field_access_level')->value;
  touch('/tmp/smoke-loaded');
  $node->save();
  return;
}
if (getenv('SMOKE_ACTION') === 'archive') {
  $manager->getStorage('node')->load(getenv('SMOKE_NID'))->set('moderation_state', 'archived')->save();
  return;
}
if (in_array(getenv('SMOKE_ACTION'), ['restrict', 'restrict-slowly'], TRUE)) {
  // Publishes a restricted edition through every review step. Prints the
  // revision that was online before.
  $node = $manager->getStorage('node')->load(getenv('SMOKE_NID'));
  echo $node->getRevisionId();
  $node->set('field_access_level', 'restricted');
  foreach (['draft', 'approved'] as $state) {
    $node->set('moderation_state', $state)->save();
  }
  // The slow one commits after somebody else has loaded the old version and had
  // time to reach the save.
  @unlink('/tmp/smoke-loaded');
  $transaction = \Drupal::database()->startTransaction();
  $node->set('moderation_state', 'published')->save();
  if (getenv('SMOKE_ACTION') === 'restrict-slowly') {
    echo " waiting\n";
    for ($i = 0; $i < 120 && !file_exists('/tmp/smoke-loaded'); $i++) {
      sleep(1);
      clearstatcache();
    }
    sleep(3);
  }
  $transaction->commitOrRelease();
  return;
}
foreach (['node' => 'title', 'user' => 'name', 'file' => 'filename'] as $type => $key) {
  $storage = $manager->getStorage($type);
  $ids = $storage->getQuery()->accessCheck(FALSE)->condition($key, 'smoke-', 'STARTS_WITH')->execute();
  $storage->delete($storage->loadMultiple($ids));
}
if (getenv('SMOKE_ACTION') !== 'create') {
  return;
}

$out = [];
foreach (['reviewer', 'editor'] as $role) {
  $account = User::create(['name' => "smoke-$role", 'status' => 1, 'roles' => [$role]]);
  $account->save();
  $out[strtoupper($role) . '_LOGIN'] = user_pass_reset_url($account);
}
$countries = array_values($manager->getStorage('taxonomy_term')->getQuery()
  ->accessCheck(FALSE)->condition('vid', 'country')->sort('tid')->range(0, 2)->execute());

$directory = 'private://smoke';
\Drupal::service('file_system')->prepareDirectory($directory, 1);
foreach (['public' => 'published', 'restricted' => 'published', 'review' => 'editorial_review'] as $name => $state) {
  file_put_contents("$directory/smoke-$name.csv", "country,year,value\n$name,2020,1.50\n$name,2021,\n");
  $file = File::create(['uri' => "$directory/smoke-$name.csv", 'filename' => "smoke-$name.csv", 'uid' => 1]);
  $file->setPermanent();
  $file->save();
  $node = Node::create([
    'type' => 'dataset',
    'title' => "smoke-$name",
    'uid' => 1,
    'field_access_level' => $name === 'restricted' ? 'restricted' : 'public',
    'field_document' => $file,
    // Fill many widgets, so that the edit form has something to get wrong.
    'field_summary' => "First line.\nSecond line.",
    'field_authors' => ['A. Author', 'B. Author'],
    'field_publication_date' => '2025-06-01',
    'field_source_url' => 'https://example.org/data?a=1&b=2',
    'field_countries' => $countries,
    'moderation_state' => $state,
  ]);
  $node->save();
  $prefix = strtoupper($name);
  $out[$prefix . '_NID'] = $node->id();
  $out[$prefix . '_VID'] = $node->getRevisionId();
  $out[$prefix . '_UUID'] = $node->uuid();
  $out[$prefix . '_FILE'] = $file->createFileUrl(FALSE);
}
foreach ($out as $key => $value) {
  echo "$key='" . $value . "'\n";
}
