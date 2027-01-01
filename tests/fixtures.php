<?php

/**
 * @file
 * Smoke test fixtures. Run with `dr php:script`,
 * SMOKE_ACTION=create|status|restrict|restrict-slowly|resave|archive|demote|delete.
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
if (getenv('SMOKE_ACTION') === 'demote') {
  user_load_by_name('smoke-reviewer')->removeRole('reviewer')->save();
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
  foreach (['/tmp/smoke.docx', '/tmp/smoke-loaded'] as $path) {
    if (file_exists($path)) {
      unlink($path);
    }
  }
  return;
}

$out = [];
$accounts = [];
// The author is a researcher too, who owns the restricted report.
foreach (['reviewer' => 'reviewer', 'editor' => 'editor', 'researcher' => 'researcher', 'author' => 'researcher'] as $name => $role) {
  $accounts[$name] = User::create(['name' => "smoke-$name", 'status' => 1, 'roles' => [$role]]);
  $accounts[$name]->save();
  $out[strtoupper($name) . '_LOGIN'] = user_pass_reset_url($accounts[$name]);
}
$countries = array_values($manager->getStorage('taxonomy_term')->getQuery()
  ->accessCheck(FALSE)->condition('vid', 'country')->sort('tid')->range(0, 2)->execute());

$directory = 'private://smoke';
\Drupal::service('file_system')->prepareDirectory($directory, 1);

/**
 * Writes the smallest Word file with a heading and a sentence.
 */
function smoke_word_file(string $path): void {
  $schemas = 'http://schemas.openxmlformats.org';
  $word = "$schemas/wordprocessingml/2006/main";
  $zip = new ZipArchive();
  $zip->open($path, ZipArchive::CREATE | ZipArchive::OVERWRITE);
  $zip->addFromString('_rels/.rels', "<Relationships xmlns='$schemas/package/2006/relationships'><Relationship Id='r1' Type='$schemas/officeDocument/2006/relationships/officeDocument' Target='word/document.xml'/></Relationships>");
  $zip->addFromString('word/document.xml', "<w:document xmlns:w='$word'><w:body><w:p><w:pPr><w:outlineLvl w:val='0'/></w:pPr><w:r><w:t>Rivers</w:t></w:r></w:p><w:p><w:r><w:t>The level was 1.50 m.</w:t></w:r></w:p></w:body></w:document>");
  $zip->close();
}

/**
 * Writes a PDF file of two pages. The second has a name under a black bar.
 */
function smoke_pdf_file(string $path): void {
  $pages = [
    'BT /F 12 Tf 72 700 Td (The level was 1.50 m.) Tj ET',
    'BT /F 12 Tf 72 700 Td (Measured by) Tj 80 0 Td (SECRET) Tj ET 150 695 60 16 re f',
  ];
  $objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Count 2 /Kids [4 0 R 6 0 R] >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>',
  ];
  foreach ($pages as $content) {
    $objects[] = '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F 3 0 R >> >> /Contents ' . (count($objects) + 2) . ' 0 R >>';
    $objects[] = '<< /Length ' . strlen($content) . " >>\nstream\n$content\nendstream";
  }
  $pdf = "%PDF-1.7\n";
  $places = '';
  foreach ($objects as $index => $object) {
    $places .= sprintf("%010d 00000 n \n", strlen($pdf));
    $pdf .= ($index + 1) . " 0 obj\n$object\nendobj\n";
  }
  $size = count($objects) + 1;
  $pdf .= "xref\n0 $size\n0000000000 65535 f \n{$places}trailer\n<< /Size $size /Root 1 0 R >>\nstartxref\n" . strlen($pdf) . "\n%%EOF\n";
  file_put_contents($path, $pdf);
}

foreach (['public' => 'published', 'restricted' => 'published', 'review' => 'editorial_review', 'word' => 'published', 'pdf' => 'published', 'rival' => 'published', 'forest' => 'published'] as $name => $state) {
  $file_name = "smoke-$name." . (['word' => 'docx', 'pdf' => 'pdf'][$name] ?? 'csv');
  if ($name === 'word') {
    smoke_word_file('/tmp/smoke.docx');
    copy('/tmp/smoke.docx', "$directory/$file_name");
  }
  elseif ($name === 'pdf') {
    smoke_pdf_file("$directory/$file_name");
  }
  elseif ($name === 'rival' || $name === 'forest') {
    // Two reports that contradict each other. The first is restricted.
    $area = $name === 'rival' ? 600 : 500;
    file_put_contents("$directory/$file_name", "Country,Year,Forest area (ha)\nKenya,2020,$area\nUganda,2020,..\n");
  }
  else {
    file_put_contents("$directory/$file_name", "country,year,value\n$name,2020,1.50\n$name,2021,\n");
  }
  $file = File::create(['uri' => "$directory/$file_name", 'filename' => $file_name, 'uid' => 1]);
  $file->setPermanent();
  $file->save();
  $node = Node::create([
    'type' => 'dataset',
    'title' => "smoke-$name",
    'uid' => $name === 'rival' ? $accounts['author']->id() : 1,
    'field_access_level' => in_array($name, ['restricted', 'rival'], TRUE) ? 'restricted' : 'public',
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
