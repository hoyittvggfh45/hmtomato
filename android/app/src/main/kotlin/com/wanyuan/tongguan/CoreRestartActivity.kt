package com.wanyuan.tongguan

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.Process

/**
 * 换核重启的交接页。
 *
 * 换核必须换进程才干净：FRB 和播放器一旦加载了某个核心库，这个进程里就换不掉了。
 * 所以在独立进程（`:core_restart`）里起这么一个前台 Activity 占住任务栈，
 * 先杀主进程，等系统察觉进程已死，再把 MainActivity 拉回来，最后自己退出。
 * 直接在后台 kill 主进程会被系统当成崩溃回收，所以必须前台交接。
 */
class CoreRestartActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private var restarting = false

    override fun onResume() {
        super.onResume()
        if (restarting) return

        val mainPid = intent.getIntExtra(EXTRA_MAIN_PID, -1)
        if (mainPid <= 0 || mainPid == Process.myPid()) {
            finishAndRemoveTask()
            return
        }
        restarting = true
        handler.postDelayed(
            {
                Process.killProcess(mainPid)
                // 给系统一点时间观察主进程已死，再拉回来。
                handler.postDelayed(
                    {
                        startActivity(
                            Intent(this, MainActivity::class.java).apply {
                                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK
                            },
                        )
                        finishAndRemoveTask()
                        Process.killProcess(Process.myPid())
                    },
                    HANDOFF_DELAY_MILLIS,
                )
            },
            HANDOFF_DELAY_MILLIS,
        )
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    companion object {
        const val EXTRA_MAIN_PID = "fqapp.core_restart.main_pid"
        private const val HANDOFF_DELAY_MILLIS = 300L
    }
}
