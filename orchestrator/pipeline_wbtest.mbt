test "planner tasks: independent tasks map to one executor each" {
  let plan =
    #|先做只读调研，再按文件拆成 5 个互不依赖的任务。
    #|```json
    #|{"tasks":[
    #|  {"id":1,"title":"改配置","deps":[]},
    #|  {"id":2,"title":"改模型","deps":[]},
    #|  {"id":3,"title":"改界面","deps":[]},
    #|  {"id":4,"title":"补测试","deps":[]},
    #|  {"id":5,"title":"写文档","deps":[]}
    #|]}
    #|```
  let tasks = parse_plan_tasks(plan)
  assert_eq(tasks.length(), 5)
  let groups = plan_task_groups(tasks, 8)
  assert_eq(groups.length(), 5)
  for g in groups {
    assert_eq(g.length(), 1)
  }
}

test "planner tasks: related tasks share one executor" {
  let plan =
    #|任务 1/2/3 独立，任务 5 依赖任务 4。
    #|{"tasks":[
    #|  {"id":1,"title":"A","deps":[]},
    #|  {"id":2,"title":"B","deps":[]},
    #|  {"id":3,"title":"C","deps":[]},
    #|  {"id":4,"title":"D","deps":[]},
    #|  {"id":5,"title":"E","deps":[4]}
    #|]}
  let tasks = parse_plan_tasks(plan)
  assert_eq(tasks.length(), 5)
  let groups = plan_task_groups(tasks, 8)
  // 4 和 5 关联 → 4 名执行者，其中一名负责两个任务。
  assert_eq(groups.length(), 4)
  let mut pair_seen = false
  for g in groups {
    if g.length() == 2 {
      pair_seen = true
      assert_eq(g[0].id, 4)
      assert_eq(g[1].id, 5)
    }
  }
  assert_true(pair_seen)
}

test "planner tasks: a fully chained plan uses one executor" {
  let plan =
    #|{"tasks":[
    #|  {"id":1,"title":"A","deps":[]},
    #|  {"id":2,"title":"B","deps":[1]},
    #|  {"id":3,"title":"C","deps":[2]},
    #|  {"id":4,"title":"D","deps":[3]}
    #|]}
  let tasks = parse_plan_tasks(plan)
  let groups = plan_task_groups(tasks, 8)
  assert_eq(groups.length(), 1)
  assert_eq(groups[0].length(), 4)
  assert_eq(groups[0][0].id, 1)
  assert_eq(groups[0][3].id, 4)
}

test "planner tasks: executor count is capped" {
  let plan =
    #|{"tasks":[
    #|  {"id":1,"title":"A","deps":[]},
    #|  {"id":2,"title":"B","deps":[]},
    #|  {"id":3,"title":"C","deps":[]},
    #|  {"id":4,"title":"D","deps":[]},
    #|  {"id":5,"title":"E","deps":[]}
    #|]}
  let tasks = parse_plan_tasks(plan)
  let groups = plan_task_groups(tasks, 3)
  assert_eq(groups.length(), 3)
  let mut total = 0
  for g in groups {
    total = total + g.length()
  }
  assert_eq(total, 5)
}

test "planner tasks: json with whitespace is still parsed" {
  let plan =
    #|计划说明
    #|{ "tasks": [
    #|  { "id": 1, "title": "A", "deps": [] },
    #|  { "id": 2, "title": "B", "deps": [1] }
    #|] }
  let tasks = parse_plan_tasks(plan)
  assert_eq(tasks.length(), 2)
  let groups = plan_task_groups(tasks, 8)
  assert_eq(groups.length(), 1)
  assert_eq(groups[0].length(), 2)
}

test "planner tasks: malformed or missing json falls back to one executor" {
  let missing = parse_plan_tasks("1. 改 A\n2. 改 B")
  assert_eq(missing.length(), 0)
  let broken = parse_plan_tasks("```json\n{\"tasks\":[}\n```")
  assert_eq(broken.length(), 0)
  let groups = plan_task_groups(missing, 8)
  assert_eq(groups.length(), 0)
}

test "planner direct answer short-circuits only without tools or task list" {
  assert_true(plan_is_direct_answer("你好！有什么可以帮你？", false))
  assert_true(plan_is_direct_answer("1+1 等于 2。", false))
  assert_false(plan_is_direct_answer("调研后修改文件", true))
  let plan_with_tasks =
    #|1. 改 A
    #|```json
    #|{"tasks":[{"id":1,"title":"改 A","deps":[]}]}
    #|```
  assert_false(plan_is_direct_answer(plan_with_tasks, false))
  assert_false(plan_is_direct_answer(plan_with_tasks, true))
}
