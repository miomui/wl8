function love.conf(t)
    t.identity = "WeLove8bit"
    t.version = "11.5"

    t.window.title = "WeLove8bit"
    t.window.width = 768
    t.window.height = 720
    t.window.minwidth = 256
    t.window.minheight = 240
    t.window.resizable = true
    t.window.vsync = 1

    -- Отключаем ненужные модули
    t.modules.physics = false
    t.modules.touch   = false
    t.modules.video   = false
    t.modules.thread  = false
end