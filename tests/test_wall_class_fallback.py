# -*- coding: utf-8 -*-
import unittest
from unittest import mock

from kv import seating, student


class WallClassFallback(unittest.TestCase):
    def test_only_seated_class(self):
        with mock.patch.dict(seating.SCHOOL, {'layouts': {'10A1': {'seats': {}}, '10A2': {}}}):
            self.assertEqual(seating.only_seated_class(), '10A1')
        with mock.patch.dict(seating.SCHOOL, {'layouts': {'10A1': {'x': 1}, '10A2': {'x': 1}}}):
            self.assertEqual(seating.only_seated_class(), '')

    def test_who_falls_back_outside_lesson(self):
        with mock.patch.object(student, 'school_now', return_value={'current': None}), \
             mock.patch.object(student, 'only_seated_class', return_value='10A1'), \
             mock.patch.object(student, 'school_student_for', return_value=('An', 12)):
            self.assertEqual(student.who('h'), ('An', '10A1', 12))


if __name__ == '__main__':
    unittest.main()
