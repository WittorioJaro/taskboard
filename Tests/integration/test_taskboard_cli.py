import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from datetime import date, timedelta
from pathlib import Path

CLI = Path(__file__).resolve().parents[2] / 'scripts/taskboard-cli'


class TaskboardCLITests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.file = Path(self.temp.name) / 'boards.json'
        self.file.write_text(json.dumps({'selectedBoardID': 'P', 'boards': [
            {'id': 'T', 'title': 'Today', 'tasks': []},
            {'id': 'P', 'title': 'Project', 'futureField': 1, 'tasks': [
                {'id': 'AAAAAAAA-0000-0000-0000-000000000001', 'title': 'First', 'createdAt': 1,
                 'isCompleted': False, 'attachments': [{'path': 'x.png'}], 'unknown': 'kept'},
                {'id': 'BBBBBBBB-0000-0000-0000-000000000002', 'title': 'Old', 'createdAt': 1,
                 'isCompleted': True, 'completedAt': 5, 'attachments': []},
            ]},
            {'id': 'O', 'title': 'Other', 'tasks': []},
        ]}))

    def cli(self, *args, ok=True):
        result = subprocess.run([sys.executable, str(CLI), *args], capture_output=True, text=True,
                                env={**os.environ, 'TASKBOARD_FILE': str(self.file)})
        reply = json.loads(result.stdout)
        self.assertEqual(reply['ok'], ok, reply)
        self.assertEqual(result.returncode, 0 if ok else 1)
        return reply

    def data(self):
        return json.loads(self.file.read_text())

    def task(self, task_id):
        return next(t for b in self.data()['boards'] for t in b['tasks'] if t['id'] == task_id)

    def test_add_task_with_options(self):
        reply = self.cli('add-task', '--board', 'project', '--title', '  New   task ', '--due', '+2',
                         '--lane', 'running', '--today')
        task = self.task(reply['task']['id'])
        self.assertEqual(task['title'], 'New task')
        self.assertEqual(task['statusOverride'], 'running')
        self.assertEqual(task['dueDate'], (date.today() + timedelta(days=2)).isoformat())
        self.assertEqual((task['plannedFor'], task['todayOrder']), (date.today().isoformat(), 0))
        tasks = self.data()['boards'][1]['tasks']
        self.assertEqual([t['title'] for t in tasks], ['First', 'New task', 'Old'])  # before completed

    def test_edits_preserve_unknown_fields(self):
        self.cli('lane', 'AAAAAAAA', 'done')
        self.cli('deadline', 'aaaaaaaa', '2026-12-01')
        data = self.data()
        self.assertEqual(data['boards'][1]['futureField'], 1)
        self.assertEqual(self.task('AAAAAAAA-0000-0000-0000-000000000001')['unknown'], 'kept')
        self.assertEqual(self.task('AAAAAAAA-0000-0000-0000-000000000001')['statusOverride'], 'done')
        self.cli('deadline', 'AAAAAAAA', 'none')
        self.assertNotIn('dueDate', self.task('AAAAAAAA-0000-0000-0000-000000000001'))

    def test_move_complete_reopen(self):
        self.cli('move', 'AAAAAAAA', '--board', 'Other')
        self.assertEqual(self.data()['boards'][2]['tasks'][0]['title'], 'First')
        self.cli('complete', 'AAAAAAAA')
        task = self.task('AAAAAAAA-0000-0000-0000-000000000001')
        self.assertTrue(task['isCompleted'])
        self.assertIn('completedAt', task)
        reply = self.cli('lane', 'AAAAAAAA', 'running')
        self.assertIn('reopened', reply['changed'])
        self.assertFalse(self.task('AAAAAAAA-0000-0000-0000-000000000001')['isCompleted'])

    def test_today_plan(self):
        self.cli('today-set', 'AAAAAAAA')
        self.cli('add-task', '--board', 'Other', '--title', 'Second', '--today')
        plan = self.cli('today')['plan']
        self.assertEqual([p['title'] for p in plan], ['First', 'Second'])
        self.cli('today-remove', 'AAAAAAAA')
        self.assertEqual([p['title'] for p in self.cli('today')['plan']], ['Second'])
        self.cli('today-set', 'BBBBBBBB', ok=False)  # completed

    def test_errors_are_json_with_hints(self):
        for args in (['lane', 'AAAAAAAA', 'nope'], ['move', 'AAAAAAAA', '--board', 'Missing'],
                     ['deadline', 'AAAAAAAA', 'someday'], ['show', 'CCCCCCCC'], ['delete-task', 'AAAAAAAA']):
            reply = self.cli(*args, ok=False)
            self.assertTrue(reply['hint'])
        self.assertEqual(len(self.data()['boards'][1]['tasks']), 2)

    def test_delete_and_listing(self):
        self.assertEqual(self.cli('tasks')['count'], 1)
        self.assertEqual(self.cli('tasks', '--all')['count'], 2)
        self.cli('delete-task', 'AAAAAAAA', '--confirm')
        self.assertEqual(self.cli('tasks')['count'], 0)

    def test_guide_and_help_document_concurrency_safety(self):
        for argv in (['guide'], ['--help'], ['help']):
            result = subprocess.run([sys.executable, str(CLI), *argv], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, argv)
            self.assertIn('boards.json.lock', result.stdout)
            self.assertIn('atomic', result.stdout.casefold())
            self.assertIn('SAFETY & CONCURRENT EDITS', result.stdout)
            self.assertIn('OUTPUT CONTRACT', result.stdout)

        sub_help = subprocess.run([sys.executable, str(CLI), 'help', 'today-add'], capture_output=True, text=True)
        self.assertEqual(sub_help.returncode, 0)
        self.assertIn('today-add', sub_help.stdout)

    def queue_first(self, image=True):
        data = self.data()
        first = data['boards'][1]['tasks'][0]
        first.update(queuedAt=20, attachments=[{'id': 'ABCD', 'fileName': 'x.png', 'path': '/other/mac/x.png'}])
        data['boards'][1]['folderPath'] = '/repo'
        data['boards'][2]['tasks'] = [{'id': 'CCCCCCCC-3', 'title': 'Older', 'createdAt': 1, 'isCompleted': False,
                                       'attachments': [], 'queuedAt': 10}]
        self.file.write_text(json.dumps(data))
        folder = self.file.parent / 'attachments'
        folder.mkdir()
        if image:
            (folder / 'abcd.png').write_bytes(b'png')  # Named by id, as the app saves downloads.
        return folder / 'abcd.png'

    def test_queue_claim_release_finish(self):
        image = self.queue_first()
        self.assertEqual([t['title'] for t in self.cli('queue')['tasks']], ['Older', 'First'])
        self.assertEqual(self.cli('claim')['task']['title'], 'Older')
        claimed = self.cli('claim')['task']
        self.assertEqual((claimed['title'], claimed['lane'], claimed['project']['folderPath']), ('First', 'running', '/repo'))
        self.assertEqual(claimed['attachments'], [{'fileName': 'x.png', 'path': str(image)}])
        self.assertIsNone(self.cli('claim')['task'])
        self.cli('claim', 'AAAAAAAA', ok=False)
        self.cli('release', 'AAAAAAAA')
        self.assertEqual(self.cli('claim', 'AAAAAAAA')['task']['title'], 'First')
        self.cli('finish', 'AAAAAAAA')
        task = self.task('AAAAAAAA-0000-0000-0000-000000000001')
        self.assertEqual((task['statusOverride'], 'queuedAt' in task, task['unknown']), ('done', True, 'kept'))

    def test_starting_or_completing_a_task_takes_it_off_the_queue(self):
        self.queue_first()
        self.cli('lane', 'AAAAAAAA', 'running')
        self.cli('complete', 'CCCCCCCC')
        self.cli('lane', 'AAAAAAAA', 'todo')
        self.cli('reopen', 'CCCCCCCC')
        self.assertEqual(self.cli('queue')['tasks'], [])

    def test_moving_a_claimed_task_back_by_hand_does_not_queue_it(self):
        self.queue_first()
        self.cli('claim', 'AAAAAAAA')
        self.cli('lane', 'AAAAAAAA', 'todo')
        self.assertEqual([t['title'] for t in self.cli('queue')['tasks']], ['Older'])

    def test_claim_waits_for_an_image_that_is_still_syncing(self):
        image = self.queue_first(image=False)
        timer = threading.Timer(1.5, image.write_bytes, [b'png'])
        timer.start()
        self.addCleanup(timer.join)
        self.assertEqual(self.cli('claim', 'AAAAAAAA')['task']['attachments'][0]['path'], str(image))


if __name__ == '__main__':
    unittest.main()
