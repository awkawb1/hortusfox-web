<?php

/*
    Testcase for LocationsModel's sub-location (parent/child) tree logic
*/

use PHPUnit\Framework\TestCase;

/**
 * Class LocationsModelTest
 */
class LocationsModelTest extends Asatru\Testing\Test
{
    /**
     * @var array
     */
    private $createdIds = [];

    /**
     * @return void
     */
    protected function setUp(): void
    {
        parent::setUp();
    }

    /**
     * @return void
     */
    protected function tearDown(): void
    {
        foreach (array_reverse($this->createdIds) as $id) {
            LocationsModel::raw('DELETE FROM `@THIS` WHERE id = ?', [$id]);
        }

        $this->createdIds = [];

        parent::tearDown();
    }

    /**
     * Creates a location and returns its id, tracking it for cleanup.
     *
     * @param string $name
     * @param int|null $parentId
     * @param bool $active
     * @return int
     */
    private function createLocation($name, $parentId = null, $active = true)
    {
        LocationsModel::addLocation($name, $parentId);

        $id = LocationsModel::raw('SELECT id FROM `@THIS` WHERE name = ? ORDER BY id DESC LIMIT 1', [$name])->first()->get('id');

        $this->createdIds[] = $id;

        if (!$active) {
            LocationsModel::editLocation($id, $name, 0, $parentId);
        }

        return $id;
    }

    /**
     * @return void
     */
    public function testGetDescendantIdsReturnsAllLevels()
    {
        $root = $this->createLocation('Test Root ' . uniqid());
        $child = $this->createLocation('Test Child ' . uniqid(), $root);
        $grandchild = $this->createLocation('Test Grandchild ' . uniqid(), $child);

        $rootDescendants = LocationsModel::getDescendantIds($root);
        $childDescendants = LocationsModel::getDescendantIds($child);
        $grandchildDescendants = LocationsModel::getDescendantIds($grandchild);

        $this->assertContains($child, $rootDescendants);
        $this->assertContains($grandchild, $rootDescendants);
        $this->assertCount(2, $rootDescendants);

        $this->assertContains($grandchild, $childDescendants);
        $this->assertCount(1, $childDescendants);

        $this->assertCount(0, $grandchildDescendants);
    }

    /**
     * @return void
     */
    public function testGetAncestorIdsReturnsChainInOrder()
    {
        $root = $this->createLocation('Test Root ' . uniqid());
        $child = $this->createLocation('Test Child ' . uniqid(), $root);
        $grandchild = $this->createLocation('Test Grandchild ' . uniqid(), $child);

        $this->assertSame([], LocationsModel::getAncestorIds($root));
        $this->assertSame([$root], LocationsModel::getAncestorIds($child));
        $this->assertSame([$child, $root], LocationsModel::getAncestorIds($grandchild));
    }

    /**
     * @return void
     */
    public function testValidateParentRejectsSelfAsParent()
    {
        $root = $this->createLocation('Test Root ' . uniqid());

        $this->expectException(\Exception::class);

        LocationsModel::validateParent($root, $root);
    }

    /**
     * @return void
     */
    public function testValidateParentRejectsDescendantAsParent()
    {
        $root = $this->createLocation('Test Root ' . uniqid());
        $child = $this->createLocation('Test Child ' . uniqid(), $root);

        $this->expectException(\Exception::class);

        LocationsModel::validateParent($root, $child);
    }

    /**
     * @return void
     */
    public function testValidateParentAllowsUnrelatedLocation()
    {
        $root = $this->createLocation('Test Root ' . uniqid());
        $child = $this->createLocation('Test Child ' . uniqid(), $root);
        $otherRoot = $this->createLocation('Test Other Root ' . uniqid());

        LocationsModel::validateParent($child, $otherRoot);

        $this->assertTrue(true);
    }

    /**
     * @return void
     */
    public function testValidateParentAllowsEmptyParent()
    {
        $root = $this->createLocation('Test Root ' . uniqid());

        LocationsModel::validateParent($root, null);
        LocationsModel::validateParent($root, '');

        $this->assertTrue(true);
    }

    /**
     * @return void
     */
    public function testGetTreePromotesChildrenOfInactiveAncestor()
    {
        $root = $this->createLocation('Test Root ' . uniqid());
        $middle = $this->createLocation('Test Middle ' . uniqid(), $root, false);
        $leaf = $this->createLocation('Test Leaf ' . uniqid(), $middle);

        $flattened = LocationsModel::getFlattenedTree(true);

        $leafNode = null;
        foreach ($flattened as $node) {
            if ($node['id'] === $leaf) {
                $leafNode = $node;
            }

            $this->assertNotSame($middle, $node['id']);
        }

        $this->assertNotNull($leafNode);
        $this->assertSame($root, $leafNode['parent_id']);
        $this->assertSame(1, $leafNode['depth']);
    }
}
