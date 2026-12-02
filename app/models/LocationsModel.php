<?php

/**
 * Class LocationsModel
 * 
 * Manages plant locations
 */ 
class LocationsModel extends \Asatru\Database\Model {
    /**
     * @param $only_active
     * @return mixed
     * @throws \Exception
     */
    public static function getAll($only_active = true)
    {
        try {
            if ($only_active) {
                return static::raw('SELECT * FROM `@THIS` WHERE active = 1 ORDER BY name ASC');
            } else {
                return static::raw('SELECT * FROM `@THIS` ORDER BY name ASC');
            }
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $only_active
     * @param $paginate
     * @param $limit
     */
    public static function getPaginated($only_active = true, $paginate = null, $limit = null)
    {
        try {
            $limit = ((is_numeric($limit) && ($limit > 0)) ? 'LIMIT ' . $limit : '');

            if ($paginate === null) {
                if ($only_active) {
                    return static::raw('SELECT * FROM `@THIS` WHERE active = 1 ORDER BY id ASC ' . $limit);
                } else {
                    return static::raw('SELECT * FROM `@THIS` ORDER BY id ASC ' . $limit);
                }
            } else {
                if ($only_active) {
                    return static::raw('SELECT * FROM `@THIS` WHERE active = 1 AND id >= ? ORDER BY id ASC ' . $limit, [$paginate]);
                } else {
                    return static::raw('SELECT * FROM `@THIS` WHERE id >= ? ORDER BY id ASC ' . $limit, [$paginate]);
                }
            }
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $id
     * @return string
     * @throws \Exception
     */
    public static function getNameById($id)
    {
        try {
            return static::raw('SELECT * FROM `@THIS` WHERE id = ? LIMIT 1', [$id])->first()?->get('name');
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @return int
     * @throws \Exception
     */
    public static function getCount()
    {
        try {
            return static::raw('SELECT COUNT(*) as count FROM `@THIS`')->first()->get('count');
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $id
     * @return mixed
     * @throws \Exception
     */
    public static function getLocationById($id)
    {
        try {
            return static::raw('SELECT * FROM `@THIS` WHERE id = ?', [$id])->first();
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $parentId
     * @return mixed
     * @throws \Exception
     */
    public static function getChildren($parentId)
    {
        try {
            return static::raw('SELECT * FROM `@THIS` WHERE parent_id = ? ORDER BY name ASC', [$parentId]);
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * Builds an in-memory adjacency map of the whole locations table so that
     * descendant/ancestor lookups and tree-building don't need a recursive
     * SQL query (not supported by this ORM) and can run cheaply pre-write.
     *
     * @return array [byId, childrenByParentId] where root-level children are
     *                keyed under 0
     * @throws \Exception
     */
    private static function buildParentMap()
    {
        try {
            $rows = static::getAll(false);

            $byId = [];
            $children = [];

            foreach ($rows as $row) {
                $byId[$row->get('id')] = $row;
                $children[$row->get('parent_id') ?? 0][] = $row->get('id');
            }

            return [$byId, $children];
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $id
     * @return array
     * @throws \Exception
     */
    public static function getDescendantIds($id)
    {
        try {
            [$byId, $children] = static::buildParentMap();

            $result = [];
            $stack = $children[$id] ?? [];

            while ($stack) {
                $cur = array_pop($stack);
                $result[] = $cur;

                foreach ($children[$cur] ?? [] as $childId) {
                    $stack[] = $childId;
                }
            }

            return $result;
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $id
     * @return array
     * @throws \Exception
     */
    public static function getAncestorIds($id)
    {
        try {
            [$byId, $children] = static::buildParentMap();

            $result = [];
            $seen = [];
            $cur = $byId[$id]?->get('parent_id');

            while (($cur !== null) && (!in_array($cur, $seen))) {
                $seen[] = $cur;
                $result[] = $cur;
                $cur = $byId[$cur]?->get('parent_id');
            }

            return $result;
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * Ensures a parent_id is either empty or points to a real location that
     * is not the location itself or one of its own descendants (no cycles).
     *
     * @param $id
     * @param $parentId
     * @return void
     * @throws \Exception
     */
    public static function validateParent($id, $parentId)
    {
        try {
            if (($parentId === null) || ($parentId === '')) {
                return;
            }

            if (!static::getLocationById($parentId)) {
                throw new \Exception(__('app.error_invalid_parent_location'));
            }

            if ($id !== null) {
                if ((int)$parentId === (int)$id) {
                    throw new \Exception(__('app.error_location_cannot_be_own_parent'));
                }

                if (in_array((int)$parentId, static::getDescendantIds($id))) {
                    throw new \Exception(__('app.error_location_cannot_be_own_parent'));
                }
            }
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * Builds the full parent -> children tree. When $only_active is set, an
     * inactive node is spliced out and its children are promoted to attach
     * to the node's own surviving parent, so the tree never drops reachable
     * active locations just because a middle ancestor is inactive.
     *
     * @param $only_active
     * @return array
     * @throws \Exception
     */
    public static function getTree($only_active = false)
    {
        try {
            [$byId, $children] = static::buildParentMap();

            $build = function ($parentId) use (&$build, $byId, $children, $only_active) {
                $result = [];

                foreach ($children[$parentId] ?? [] as $childId) {
                    $row = $byId[$childId];
                    $subtree = $build($childId);

                    if (($only_active) && (!$row->get('active'))) {
                        $result = array_merge($result, $subtree);
                        continue;
                    }

                    $result[] = ['location' => $row, 'children' => $subtree];
                }

                return $result;
            };

            return $build(0);
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * Pre-order flattens getTree() into rows annotated with depth/label, for
     * both the real-tree admin/dashboard UI and the indented-flat <select>
     * fallbacks used everywhere a plain dropdown can't nest.
     *
     * @param $only_active
     * @param $excludeSubtreeOf When set, drops that location id and all of
     *                           its descendants (used by parent pickers so a
     *                           location can't be reparented under itself).
     * @return array
     * @throws \Exception
     */
    public static function getFlattenedTree($only_active = false, $excludeSubtreeOf = null)
    {
        try {
            $tree = static::getTree($only_active);

            $excludeIds = ($excludeSubtreeOf !== null)
                ? array_merge([(int)$excludeSubtreeOf], static::getDescendantIds($excludeSubtreeOf))
                : [];

            $flatten = function ($nodes, $depth, $parentId) use (&$flatten, $excludeIds) {
                $out = [];

                foreach ($nodes as $node) {
                    $row = $node['location'];

                    if (in_array($row->get('id'), $excludeIds)) {
                        continue;
                    }

                    $out[] = [
                        'id' => $row->get('id'),
                        'name' => $row->get('name'),
                        'icon' => $row->get('icon'),
                        'active' => $row->get('active'),
                        'depth' => $depth,
                        'parent_id' => $parentId,
                        'has_children' => count($node['children']) > 0,
                        'label' => str_repeat("\u{00A0}\u{00A0}\u{00A0}\u{00A0}", $depth) . (($depth > 0) ? "\u{2014} " : '') . $row->get('name'),
                        'row' => $row,
                    ];

                    $out = array_merge($out, $flatten($node['children'], $depth + 1, $row->get('id')));
                }

                return $out;
            };

            return $flatten($tree, 0, null);
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $name
     * @param $parentId
     * @return void
     * @throws \Exception
     */
    public static function addLocation($name, $parentId = null)
    {
        try {
            static::validateParent(null, $parentId);

            static::raw('INSERT INTO `@THIS` (name, parent_id) VALUES(?, ?)', [
                $name, (($parentId !== null) && ($parentId !== '')) ? $parentId : null
            ]);
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $id
     * @param $name
     * @param $active
     * @param $parentId
     * @return void
     * @throws \Exception
     */
    public static function editLocation($id, $name, $active, $parentId = null)
    {
        try {
            static::validateParent($id, $parentId);

            static::raw('UPDATE `@THIS` SET name = ?, active = ?, parent_id = ? WHERE id = ?', [
                $name, $active, (($parentId !== null) && ($parentId !== '')) ? $parentId : null, $id
            ]);
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $id
     * @return void
     * @throws \Exception
     */
    public static function setPhoto($id)
    {
        try {
            if ((!isset($_FILES['photo'])) || ($_FILES['photo']['error'] !== UPLOAD_ERR_OK)) {
                throw new \Exception('No image provided');
            }

            static::clearPhoto($id);

            $file_ext = UtilsModule::getImageExt($_FILES['photo']['tmp_name']);

            if ($file_ext === null) {
                throw new \Exception('File is not a valid image');
            }

            $file_name = md5(random_bytes(55) . date('Y-m-d H:i:s'));

            move_uploaded_file($_FILES['photo']['tmp_name'], public_path('/img/' . $file_name . '.' . $file_ext));

            if (!UtilsModule::createThumbFile(public_path('/img/' . $file_name . '.' . $file_ext), UtilsModule::getImageType($file_ext, public_path('/img/' . $file_name)), public_path('/img/' . $file_name), $file_ext)) {
                throw new \Exception('createThumbFile failed');
            }

            $fullFileName = $file_name . '_thumb.' . $file_ext;

            static::raw('UPDATE `@THIS` SET icon = ? WHERE id = ?', [$fullFileName, $id]);
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $id
     * @return void
     * @throws \Exception
     */
    public static function clearPhoto($id)
    {
        try {
            $item = static::raw('SELECT * FROM `@THIS` WHERE id = ?', [$id])->first();
            if (!$item) {
                throw new \Exception('Item not found: ' . $id);
            }

            if ($item->get('icon')) {
                $thumb_photo = $item->get('icon');
                $full_photo = str_replace('_thumb', '', $item->get('icon'));

                if (file_exists(public_path() . '/img/' . $thumb_photo)) {
                    unlink(public_path() . '/img/' . $thumb_photo);
                }

                if (file_exists(public_path() . '/img/' . $full_photo)) {
                    unlink(public_path() . '/img/' . $full_photo);
                }

                static::raw('UPDATE `@THIS` SET icon = NULL WHERE id = ?', [$id]);
            }
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $id
     * @param $notes
     * @return void
     * @throws \Exception
     */
    public static function saveNotes($id, $notes)
    {
        try {
            static::raw('UPDATE `@THIS` SET notes = ? WHERE id = ?', [
                $notes, $id
            ]);
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $id
     * @param $target
     * @return void
     * @throws \Exception
     */
    public static function removeLocation($id, $target)
    {
        try {
            if (count(static::getChildren($id)) > 0) {
                throw new \Exception(__('app.error_location_has_children'));
            }

            if ((static::getCount() <= 1) && (PlantsModel::getPlantCount($id))) {
                throw new \Exception(__('app.error_room_not_empty'));
            }

            PlantsModel::migratePlants($id, $target);

            static::clearPhoto($id);

            static::raw('DELETE FROM `@THIS` WHERE id = ?', [$id]);
        } catch (\Exception $e) {
            throw $e;
        }
    }

    /**
     * @param $id
     * @return bool
     * @throws \Exception
     */
    public static function isActive($id)
    {
        try {
            $data = static::raw('SELECT * FROM `@THIS` WHERE id = ? AND active = 1', [$id])->first();
            return $data !== null;
        } catch (\Exception $e) {
            throw $e;
        }
    }
}