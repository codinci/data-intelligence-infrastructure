<?php

/**
 * @file
 * Smoke test fixtures. Run with `dr php:script`, SMOKE_ACTION=create|delete.
 *
 * Everything is prefixed "smoke-", and only that is ever deleted.
 */

use Drupal\file\Entity\File;
use Drupal\node\Entity\Node;
use Drupal\user\Entity\User;

$manager = \Drupal::entityTypeManager();
foreach (['node' => 'title', 'user' => 'name', 'file' => 'filename'] as $type => $key) {
  $storage = $manager->getStorage($type);
  $ids = $storage->getQuery()->accessCheck(FALSE)->condition($key, 'smoke-', 'STARTS_WITH')->execute();
  $storage->delete($storage->loadMultiple($ids));
}
if (getenv('SMOKE_ACTION') !== 'create') {
  return;
}

$account = User::create(['name' => 'smoke-reviewer', 'status' => 1, 'roles' => ['reviewer']]);
$account->save();
$out = ['LOGIN' => user_pass_reset_url($account)];

$directory = 'private://smoke';
\Drupal::service('file_system')->prepareDirectory($directory, 1);
foreach (['public' => 'published', 'restricted' => 'published', 'review' => 'editorial_review'] as $name => $state) {
  file_put_contents("$directory/smoke-$name.csv", "country,year,value\n");
  $file = File::create(['uri' => "$directory/smoke-$name.csv", 'filename' => "smoke-$name.csv", 'uid' => 1]);
  $file->setPermanent();
  $file->save();
  $node = Node::create([
    'type' => 'dataset',
    'title' => "smoke-$name",
    'uid' => 1,
    'field_access_level' => $name === 'restricted' ? 'restricted' : 'public',
    'field_document' => $file,
    'moderation_state' => $state,
  ]);
  $node->save();
  $prefix = strtoupper($name);
  $out[$prefix . '_NID'] = $node->id();
  $out[$prefix . '_UUID'] = $node->uuid();
  $out[$prefix . '_FILE'] = $file->createFileUrl(FALSE);
}
foreach ($out as $key => $value) {
  echo "$key='" . $value . "'\n";
}
